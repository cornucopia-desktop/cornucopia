//! helix-lsp's language servers behind a C ABI. One worker thread runs tokio and owns helix's
//! Registry; the frame sends it commands and takes its messages. A served document's changes are
//! sent from the frame, in order, so the worker's copy of each text is the server's.

use std::collections::{HashMap, HashSet, VecDeque};
use std::ffi::c_char;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::thread::JoinHandle;
use std::time::Duration;

use futures_util::StreamExt;
use futures_util::future::join_all;
use helix_core::{ChangeSet, Rope};
use helix_lsp::{Call, LanguageServerId, MethodCall, Notification, Registry, jsonrpc, lsp};
use serde_json::{Value, json};
use tokio::sync::mpsc::{UnboundedReceiver, UnboundedSender, unbounded_channel};

use crate::ffi::require;
use crate::helix_document::{self, HelixDocument};
use crate::helix_language::{handed_out, loader, loader_swap, path};

const SHUTDOWN_WAIT: Duration = Duration::from_secs(1); // for every server at quit, together

pub struct HelixLanguageServers {
    commands: UnboundedSender<Command>,
    messages: Arc<Mutex<VecDeque<String>>>,
    worker: Option<JoinHandle<()>>,
    identifiers_given: u64,
}

enum Command {
    Open { identifier: u64, path: PathBuf, text: Rope },
    Change { identifier: u64, before: Rope, after: Rope, changes: ChangeSet },
    Save { identifier: u64 },
    Close { identifier: u64 },
    Workspace { folder: PathBuf },
    Quit,
}

/// A document as its servers have it.
struct Served {
    uri: lsp::Url,
    language_id: String,
    version: i32,
    text: Rope,
    servers: Vec<LanguageServerId>,
    opened: HashSet<LanguageServerId>, // told of it: initialized when it was opened, or since
}

struct Worker {
    registry: Registry,
    documents: HashMap<u64, Served>,
    messages: Arc<Mutex<VecDeque<String>>>,
    wake: extern "C" fn(),
    said: HashSet<String>, // servers whose failure to start was said, once each
}

enum Event {
    Command(Option<Command>),
    Call(LanguageServerId, Call),
}

impl Worker {
    async fn run(mut self, mut commands: UnboundedReceiver<Command>) {
        loop {
            let event = tokio::select! {
                command = commands.recv() => Event::Command(command),
                Some((server, call)) = self.registry.incoming.next() => Event::Call(server, call),
            };
            match event {
                Event::Command(None | Some(Command::Quit)) => break,
                Event::Command(Some(command)) => self.command(command),
                Event::Call(server, call) => self.call(server, call).await,
            }
        }
        let clients: Vec<_> = self.registry.iter_clients().cloned().collect();
        let shutdowns = join_all(clients.iter().map(|client| client.shutdown_and_exit()));
        tokio::time::timeout(SHUTDOWN_WAIT, shutdowns).await.ok();
    }

    fn say(&self, message: String) {
        self.messages.lock().unwrap().push_back(message);
        (self.wake)();
    }

    fn command(&mut self, command: Command) {
        match command {
            Command::Open { identifier, path, text } => self.open(identifier, &path, text),
            Command::Change { identifier, before, after, changes } => {
                let Some(served) = self.documents.get_mut(&identifier) else {
                    return;
                };
                served.text = after;
                served.version += 1;
                let document = lsp::VersionedTextDocumentIdentifier { uri: served.uri.clone(), version: served.version };
                for server in &served.opened {
                    if let Some(client) = self.registry.get_by_id(*server) {
                        client.text_document_did_change(document.clone(), &before, &served.text, &changes);
                    }
                }
            }
            Command::Save { identifier } => {
                let Some(served) = self.documents.get(&identifier) else {
                    return;
                };
                for server in &served.opened {
                    if let Some(client) = self.registry.get_by_id(*server) {
                        client.text_document_did_save(lsp::TextDocumentIdentifier { uri: served.uri.clone() }, &served.text);
                    }
                }
            }
            Command::Close { identifier } => {
                let Some(served) = self.documents.remove(&identifier) else {
                    return;
                };
                for server in &served.opened {
                    if let Some(client) = self.registry.get_by_id(*server) {
                        client.text_document_did_close(lsp::TextDocumentIdentifier { uri: served.uri.clone() });
                    }
                }
            }
            Command::Workspace { folder } => helix_stdx::env::set_working_directory_only(folder),
            Command::Quit => {}
        }
    }

    /// Its language's servers, started when none runs for its root. One already initialized is
    /// told of it now; another once it is.
    fn open(&mut self, identifier: u64, path: &Path, text: Rope) {
        let loader = loader();
        let Some(language) = loader.language_for_filename(path) else {
            return;
        };
        let configuration = loader.language(language).config();
        let Ok(uri) = lsp::Url::from_file_path(path) else {
            return;
        };
        let language_id = configuration.language_server_language_id.clone().unwrap_or_else(|| configuration.language_id.clone());
        let mut served = Served { uri, language_id, version: 0, text, servers: Vec::new(), opened: HashSet::new() };
        let mut failed = Vec::new();
        for (name, started) in self.registry.get(configuration, Some(path), &[], false) {
            match started {
                Ok(client) => {
                    served.servers.push(client.id());
                    if client.is_initialized() {
                        client.text_document_did_open(served.uri.clone(), served.version, &served.text, served.language_id.clone());
                        served.opened.insert(client.id());
                    }
                }
                Err(error) => failed.push((name, error)),
            }
        }
        for (name, error) in failed {
            if self.said.insert(name.clone()) {
                self.say(format!("{name} did not start: {error}"));
            }
        }
        self.documents.insert(identifier, served);
    }

    async fn call(&mut self, server: LanguageServerId, call: Call) {
        let Some(client) = self.registry.get_by_id(server).cloned() else {
            return;
        };
        match call {
            Call::Notification(jsonrpc::Notification { method, params, .. }) => match Notification::parse(&method, params) {
                Ok(Notification::Initialized) => {
                    if let Some(configuration) = client.config() {
                        client.did_change_configuration(configuration.clone());
                    }
                    for served in self.documents.values_mut() {
                        if served.servers.contains(&server) && served.opened.insert(server) {
                            client.text_document_did_open(served.uri.clone(), served.version, &served.text, served.language_id.clone());
                        }
                    }
                }
                Ok(Notification::Exit) => {
                    for served in self.documents.values_mut() {
                        served.servers.retain(|each| *each != server);
                        served.opened.remove(&server);
                    }
                    self.registry.remove_by_id(server);
                    self.say(format!("{} exited", client.name()));
                }
                Ok(Notification::ShowMessage(params)) => self.say(format!("{}: {}", client.name(), params.message)),
                // (hole lsp-diagnostics) the diagnostics a server publishes are dropped.
                Ok(Notification::PublishDiagnostics(_) | Notification::LogMessage(_) | Notification::ProgressMessage(_)) | Err(_) => {}
            },
            Call::MethodCall(jsonrpc::MethodCall { method, params, id, .. }) => {
                let reply = match MethodCall::parse(&method, params) {
                    Ok(MethodCall::WorkDoneProgressCreate(_) | MethodCall::RegisterCapability(_) | MethodCall::UnregisterCapability(_) | MethodCall::WorkspaceDiagnosticRefresh) => Ok(Value::Null),
                    Ok(MethodCall::WorkspaceFolders) => Ok(json!(&*client.workspace_folders().await)),
                    Ok(MethodCall::WorkspaceConfiguration(params)) => Ok(json!(configuration_sections(client.config(), &params))),
                    Ok(MethodCall::ShowMessageRequest(params)) => {
                        self.say(format!("{}: {}", client.name(), params.message));
                        Ok(Value::Null)
                    }
                    Ok(MethodCall::ApplyWorkspaceEdit(_) | MethodCall::ShowDocument(_)) | Err(helix_lsp::Error::Unhandled) => Err(jsonrpc::Error {
                        code: jsonrpc::ErrorCode::MethodNotFound,
                        message: format!("pearuser does not take {method}"),
                        data: None,
                    }),
                    Err(error) => Err(jsonrpc::Error { code: jsonrpc::ErrorCode::ParseError, message: format!("malformed {method}: {error}"), data: None }),
                };
                client.reply(id, reply).ok();
            }
            Call::Invalid { .. } => {}
        }
    }
}

/// Each section asked for, from the server's config in languages.toml, as helix answers.
fn configuration_sections(configuration: Option<&Value>, params: &lsp::ConfigurationParams) -> Vec<Option<Value>> {
    params
        .items
        .iter()
        .map(|item| {
            let mut found = configuration?;
            for part in item.section.as_deref().unwrap_or_default().split('.').filter(|part| !part.is_empty()) {
                found = found.get(part)?;
            }
            Some(found.clone())
        })
        .collect()
}

unsafe fn servers<'a>(servers: *mut HelixLanguageServers) -> &'a mut HelixLanguageServers {
    require(!servers.is_null(), "null language servers");
    unsafe { &mut *servers }
}

impl HelixLanguageServers {
    fn send(&self, command: Command) {
        self.commands.send(command).ok(); // a worker that never started drops it
    }

    /// The document's changes since the last send.
    fn sync(&self, document: &mut HelixDocument) {
        let Some(identifier) = document.served() else {
            return;
        };
        if let Some((unsent, after)) = document.unsent_take() {
            self.send(Command::Change { identifier, before: unsent.before, after, changes: unsent.changes });
        }
    }
}

/// The worker, started; wake is called from it whenever a message waits.
/// `helix_language_servers_stop` stops it.
#[unsafe(no_mangle)]
pub extern "C" fn helix_language_servers_start(wake: Option<extern "C" fn()>) -> *mut HelixLanguageServers {
    require(wake.is_some(), "a null wake");
    let wake = wake.unwrap();
    let (commands, received) = unbounded_channel();
    let messages = Arc::new(Mutex::new(VecDeque::new()));
    let worker_messages = messages.clone();
    let worker = std::thread::Builder::new().name("language-servers".into()).spawn(move || {
        let runtime = match tokio::runtime::Builder::new_current_thread().enable_all().build() {
            Ok(runtime) => runtime,
            Err(error) => {
                worker_messages.lock().unwrap().push_back(format!("no language servers: {error}"));
                wake();
                return;
            }
        };
        runtime.block_on(async {
            let worker = Worker { registry: Registry::new(loader_swap()), documents: HashMap::new(), messages: worker_messages, wake, said: HashSet::new() };
            worker.run(received).await;
        });
    });
    if let Err(error) = &worker {
        messages.lock().unwrap().push_back(format!("no language servers: {error}"));
    }
    Box::into_raw(Box::new(HelixLanguageServers { commands, messages, worker: worker.ok(), identifiers_given: 0 }))
}

/// Every server is asked to shut down, waited on for a second at most, then killed; servers is freed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_stop(servers: *mut HelixLanguageServers) {
    require(!servers.is_null(), "null language servers");
    let mut servers = unsafe { Box::from_raw(servers) };
    servers.send(Command::Quit);
    if let Some(worker) = servers.worker.take() {
        worker.join().ok();
    }
}

/// The folder a server's root is searched from: helix's working folder, the process staying put.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_workspace(servers: *mut HelixLanguageServers, folder: *const c_char) {
    require(!folder.is_null(), "a null folder");
    let servers = unsafe { self::servers(servers) };
    servers.send(Command::Workspace { folder: unsafe { path(folder) }.to_path_buf() });
}

/// The servers of the language helix's languages.toml gives path follow the document from now on.
/// Nothing for a language with none, or a document already followed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_open(servers: *mut HelixLanguageServers, document: *mut HelixDocument, path: *const c_char) {
    require(!path.is_null(), "a null path");
    let servers = unsafe { self::servers(servers) };
    let document = unsafe { helix_document::document(document) };
    let path = std::path::absolute(unsafe { self::path(path) }).unwrap_or_default();
    let loader = loader();
    let configured = loader.language_for_filename(&path).is_some_and(|language| !loader.language(language).config().language_servers.is_empty());
    if !configured || document.served().is_some() {
        return;
    }
    servers.identifiers_given += 1;
    let identifier = servers.identifiers_given;
    document.serve(identifier);
    servers.send(Command::Open { identifier, path, text: document.rope() });
}

/// The document's changes since the last sync go to its servers. Nothing for one not followed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_sync(servers: *mut HelixLanguageServers, document: *mut HelixDocument) {
    let servers = unsafe { self::servers(servers) };
    servers.sync(unsafe { helix_document::document(document) });
}

/// Its file was written with its text.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_saved(servers: *mut HelixLanguageServers, document: *mut HelixDocument) {
    let servers = unsafe { self::servers(servers) };
    let document = unsafe { helix_document::document(document) };
    servers.sync(document);
    if let Some(identifier) = document.served() {
        servers.send(Command::Save { identifier });
    }
}

/// Its servers stop following it; call before `helix_document_close`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_close(servers: *mut HelixLanguageServers, document: *mut HelixDocument) {
    let servers = unsafe { self::servers(servers) };
    let document = unsafe { helix_document::document(document) };
    if let Some(served) = document.unserve() {
        servers.send(Command::Close { identifier: served.identifier });
    }
}

/// The oldest message waiting, into message, which `helix_string_free` frees. false with none.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_message_take(servers: *mut HelixLanguageServers, message: *mut *mut c_char) -> bool {
    require(!message.is_null(), "a null message");
    let servers = unsafe { self::servers(servers) };
    let Some(taken) = servers.messages.lock().unwrap().pop_front() else {
        return false;
    };
    unsafe { *message = handed_out(taken) };
    true
}
