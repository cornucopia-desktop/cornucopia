//! helix-lsp's language servers behind a C ABI. One worker thread runs tokio and owns helix's
//! Registry; the frame sends it commands and takes its messages. A served document's changes are
//! sent from the frame, in order, so the worker's copy of each text is the server's.

use std::collections::{HashMap, HashSet, VecDeque};
use std::future::Future;
use std::ffi::c_char;
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::{Arc, Mutex};
use std::thread::JoinHandle;
use std::time::Duration;

use futures_util::StreamExt;
use futures_util::future::join_all;
use helix_core::{ChangeSet, Rope, Tendril, chars::char_is_word, diff::compare_ropes, indent::IndentStyle};
use helix_lsp::{
    Call, LanguageServerId, MethodCall, Notification, OffsetEncoding, Registry, jsonrpc, lsp,
    util::{generate_transaction_from_edits, lsp_pos_to_pos, lsp_range_to_range, pos_to_lsp_pos},
};
use serde_json::{Value, json};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWriteExt};
use tokio::sync::mpsc::{UnboundedReceiver, UnboundedSender, unbounded_channel};
use tokio::task::AbortHandle;

use crate::ffi::require;
use crate::helix_document::{self, HelixDocument, HelixIndent, HelixText};
use crate::helix_language::{handed_out, loader, loader_swap, path};

const SHUTDOWN_WAIT: Duration = Duration::from_secs(1); // for every server at quit, together
const COMPLETION_PAUSE: Duration = Duration::from_millis(250); // helix's completion-timeout
const COMPLETION_WORD: usize = 2; // chars of a word before a pause in it asks: helix's completion-trigger-len
const HOVER_PAUSE: Duration = Duration::from_millis(500); // the mouse resting on a char before it asks
const PLACE_FILE_CAP: u64 = 16 << 20; // bytes of a file not open read to place a column in it
const FORMATTER_WAIT: Duration = Duration::from_secs(20); // helix-lsp's own request timeout
const FORMATTED_CAP: u64 = 64 << 20; // bytes a formatter may print, on stdout and on stderr

pub struct HelixLanguageServers {
    commands: UnboundedSender<Command>,
    messages: Arc<Mutex<VecDeque<String>>>,
    diagnostics: Arc<Mutex<Diagnostics>>,
    worker: Option<JoinHandle<()>>,
    identifiers_given: u64,
    handed_out: Vec<HelixDiagnostic>, // the last diagnostics handed out, valid until the next hand out
    handed_out_files: Vec<HelixFileDiagnostic>, // likewise for every file's
    handed_out_texts: Vec<String>, // their messages and paths
    offered: Arc<Mutex<HashMap<u64, Offered>>>, // by document: the list that last came back
    asked: HashMap<u64, u64>, // by document: the completion asked for, by its request
    requests_given: u64,
    shown: HashMap<u64, Offered>, // by document: the list handed out, until it is taken or closed
    handed_out_offers: Vec<HelixOffer>, // the shown list's, valid until the next completion call
    places: Answer<Vec<Place>>,
    asked_places: Option<u64>,
    handed_out_places: Vec<HelixPlace>, // valid until the next take
    handed_out_place_paths: Vec<String>,
    hover: Answer<Option<String>>,
    asked_hover: Option<u64>,
    handed_out_hover: String, // valid until the next take
    formatting: Answer<Reply<Formatted>>,
    asked_format: Option<u64>,
    handed_out_format_problem: String, // valid until the next take
}

/// The answer to the request of its kind asked last, by that request's number.
type Answer<T> = Arc<Mutex<Option<(u64, T)>>>;

/// What was said to a request asked of a document.
enum Reply<R> {
    Untaken, // nothing of the document takes the request
    Failed(String),
    Said(R),
}

impl<R> Reply<R> {
    fn said(self) -> Option<R> {
        match self {
            Reply::Said(said) => Some(said),
            Reply::Untaken | Reply::Failed(_) => None,
        }
    }

    fn map<U>(self, said: impl FnOnce(R) -> U) -> Reply<U> {
        match self {
            Reply::Untaken => Reply::Untaken,
            Reply::Failed(problem) => Reply::Failed(problem),
            Reply::Said(each) => Reply::Said(said(each)),
        }
    }
}

/// The changes that format the text it was asked of.
struct Formatted {
    before: Rope,
    changes: ChangeSet,
}

#[repr(i32)]
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum HelixFormatting {
    Formatted,
    Unformatted, // nothing of the text formats it
    Failed,
}

/// Where a definition or a reference is: its line and column in chars, counted from 0.
struct Place {
    path: String,
    line: usize,
    column: usize,
}

#[repr(C)]
pub struct HelixPlace {
    pub path: HelixText,
    pub line: usize,
    pub column: usize,
}

#[repr(C)]
pub struct HelixPlaces {
    pub pointer: *const HelixPlace,
    pub length: usize,
}

/// What the places asked for are of the name at the caret.
#[derive(Clone, Copy)]
enum Placing {
    Definition,
    References,
}

/// A completion list its servers offered for the word before the caret, against the text it was
/// asked of: start is where the word starts, caret and length the caret and the text's chars.
struct Offered {
    request: u64,
    start: usize,
    caret: usize,
    length: usize,
    offers: Vec<Offer>,
}

struct Offer {
    label: String,
    detail: String,
    filter: String, // what typing is matched against
    edit: Edit,
    more: Vec<Edit>, // elsewhere in the text, as an import
}

/// text in place of from..to, in chars.
struct Edit {
    from: usize,
    to: usize,
    text: String,
}

#[repr(C)]
pub struct HelixOffer {
    pub label: HelixText,
    pub detail: HelixText,
    pub filter: HelixText,
}

/// In order of the servers' sort text; start is the char the completed word starts at.
#[repr(C)]
pub struct HelixCompletion {
    pub start: usize,
    pub pointer: *const HelixOffer,
    pub length: usize,
}

/// What the servers published, by file.
type Diagnostics = HashMap<PathBuf, Vec<Published>>;

/// One server's diagnostics of one file, in its offset encoding.
struct Published {
    server: LanguageServerId,
    encoding: OffsetEncoding,
    diagnostics: Vec<lsp::Diagnostic>,
}

/// In order of how bad; one a server gives none of is an error, as the protocol leaves to the client.
#[repr(i32)]
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Debug)]
pub enum HelixSeverity {
    Error,
    Warning,
    Information,
    Hint,
}

/// Where it starts in the document, in chars, counted from 0.
#[repr(C)]
pub struct HelixDiagnostic {
    pub line: usize,
    pub column: usize,
    pub severity: HelixSeverity,
    pub message: HelixText,
}

#[repr(C)]
pub struct HelixDiagnostics {
    pub pointer: *const HelixDiagnostic,
    pub length: usize,
}

/// A file's, open or not: its line as the server gave it, counted from 0.
#[repr(C)]
pub struct HelixFileDiagnostic {
    pub path: HelixText,
    pub line: usize,
    pub severity: HelixSeverity,
    pub message: HelixText,
}

#[repr(C)]
pub struct HelixFileDiagnostics {
    pub pointer: *const HelixFileDiagnostic,
    pub length: usize,
}

enum Command {
    Open { identifier: u64, path: PathBuf, text: Rope },
    Change { identifier: u64, before: Rope, after: Rope, changes: ChangeSet },
    Save { identifier: u64 },
    Close { identifier: u64 },
    Complete { identifier: u64, request: u64, caret: usize },
    Typed { identifier: u64, request: u64, caret: usize, character: char },
    CompletionCancel { identifier: u64 },
    Places { identifier: u64, request: u64, caret: usize, placing: Placing },
    Hover { identifier: u64, request: u64, at: usize },
    HoverCancel,
    Format { identifier: u64, request: u64, options: lsp::FormattingOptions },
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
    diagnostics: Arc<Mutex<Diagnostics>>,
    wake: extern "C" fn(),
    said: HashSet<String>, // servers whose failure to start was said, once each
    offered: Arc<Mutex<HashMap<u64, Offered>>>,
    asking: HashMap<u64, AbortHandle>, // by document: the completion waiting on its pause or servers
    places: Answer<Vec<Place>>,
    asking_places: Option<AbortHandle>,
    hover: Answer<Option<String>>,
    asking_hover: Option<AbortHandle>,
    formatting: Answer<Reply<Formatted>>,
    asking_format: Option<AbortHandle>,
}

/// Why a completion is asked for.
#[derive(Clone, Copy)]
enum Asking {
    Invoked,
    Typed(char),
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
            Command::Complete { identifier, request, caret } => self.completion_ask(identifier, request, caret, Asking::Invoked),
            Command::Typed { identifier, request, caret, character } => self.completion_ask(identifier, request, caret, Asking::Typed(character)),
            Command::CompletionCancel { identifier } => self.completion_cancel(identifier),
            Command::Places { identifier, request, caret, placing } => {
                abort(&mut self.asking_places);
                let texts: HashMap<PathBuf, Rope> = self.documents.values().filter_map(|served| Some((served.uri.to_file_path().ok()?, served.text.clone()))).collect();
                let placed = move |reply: Reply<Option<Vec<lsp::Location>>>, encoding| places_of(reply.said().flatten().unwrap_or_default(), encoding, texts);
                self.asking_places = match placing {
                    Placing::Definition => self.answer_ask(identifier, request, caret, Duration::ZERO, self.places.clone(), placed, |client, document, position| {
                        let reply = client.goto_definition(document, position, None)?;
                        Some(async move { reply.await.map(|found| found.map(definitions)) })
                    }),
                    Placing::References => self.answer_ask(identifier, request, caret, Duration::ZERO, self.places.clone(), placed, |client, document, position| client.goto_reference(document, position, true, None)),
                };
            }
            Command::Hover { identifier, request, at } => {
                abort(&mut self.asking_hover);
                let shown = |reply: Reply<Option<lsp::Hover>>, _| reply.said().flatten().map(|hover| hover_text(hover.contents)).filter(|text| !text.trim().is_empty());
                self.asking_hover = self.answer_ask(identifier, request, at, HOVER_PAUSE, self.hover.clone(), shown, |client, document, position| client.text_document_hover(document, position, None));
            }
            Command::HoverCancel => abort(&mut self.asking_hover),
            Command::Format { identifier, request, options } => self.format_ask(identifier, request, options),
            Command::Close { identifier } => {
                self.completion_cancel(identifier);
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
                    self.unpublish_all(server);
                    self.registry.remove_by_id(server);
                    self.say(format!("{} exited", client.name()));
                }
                Ok(Notification::ShowMessage(params)) => self.say(format!("{}: {}", client.name(), params.message)),
                Ok(Notification::PublishDiagnostics(params)) => {
                    if let Ok(path) = params.uri.to_file_path() {
                        self.publish(path, Published { server, encoding: client.offset_encoding(), diagnostics: params.diagnostics });
                    }
                }
                Ok(Notification::LogMessage(_) | Notification::ProgressMessage(_)) | Err(_) => {}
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

impl Worker {
    /// Its server's diagnostics of path are replaced; an empty list clears them, as the protocol says.
    fn publish(&self, path: PathBuf, published: Published) {
        let mut diagnostics = self.diagnostics.lock().unwrap();
        let file = diagnostics.entry(path.clone()).or_default();
        file.retain(|each| each.server != published.server);
        if !published.diagnostics.is_empty() {
            file.push(published);
        }
        if file.is_empty() {
            diagnostics.remove(&path);
        }
        drop(diagnostics);
        (self.wake)();
    }

    /// Every diagnostic server published goes.
    fn unpublish_all(&self, server: LanguageServerId) {
        let mut diagnostics = self.diagnostics.lock().unwrap();
        diagnostics.values_mut().for_each(|file| file.retain(|each| each.server != server));
        diagnostics.retain(|_, file| !file.is_empty());
        drop(diagnostics);
        (self.wake)();
    }
}

impl Worker {
    /// In place of any asked before: now from the servers a typed character triggers, else after
    /// the pause from every server, for a word long enough. Nothing for another character.
    fn completion_ask(&mut self, identifier: u64, request: u64, caret: usize, asking: Asking) {
        self.completion_cancel(identifier);
        let Some(served) = self.documents.get(&identifier) else {
            return;
        };
        let text = served.text.clone();
        let caret = caret.min(text.len_chars());
        let start = word_start(&text, caret);
        let completing: Vec<_> = served
            .opened
            .iter()
            .filter_map(|server| self.registry.get_by_id(*server))
            .filter(|client| client.capabilities().completion_provider.is_some())
            .cloned()
            .collect();
        let invoked = lsp::CompletionContext { trigger_kind: lsp::CompletionTriggerKind::INVOKED, trigger_character: None };
        let (pause, context, clients) = match asking {
            Asking::Invoked => (Duration::ZERO, invoked, completing),
            Asking::Typed(character) => {
                let typed = character.to_string();
                let triggered: Vec<_> = completing
                    .iter()
                    .filter(|client| client.capabilities().completion_provider.as_ref().and_then(|provider| provider.trigger_characters.as_ref()).is_some_and(|triggers| triggers.contains(&typed)))
                    .cloned()
                    .collect();
                if !triggered.is_empty() {
                    (Duration::ZERO, lsp::CompletionContext { trigger_kind: lsp::CompletionTriggerKind::TRIGGER_CHARACTER, trigger_character: Some(typed) }, triggered)
                } else if char_is_word(character) && caret - start >= COMPLETION_WORD {
                    (COMPLETION_PAUSE, invoked, completing)
                } else {
                    return;
                }
            }
        };
        if clients.is_empty() {
            return;
        }
        let document = lsp::TextDocumentIdentifier { uri: served.uri.clone() };
        let offered = self.offered.clone();
        let wake = self.wake;
        let task = tokio::spawn(async move {
            tokio::time::sleep(pause).await;
            let asks = clients.iter().filter_map(|client| {
                let encoding = client.offset_encoding();
                let reply = client.completion(document.clone(), pos_to_lsp_pos(&text, caret, encoding), None, context.clone())?;
                Some(async move { (reply.await, encoding) })
            });
            let mut sorted: Vec<(String, Offer)> = Vec::new(); // by the server's sort text
            for (reply, encoding) in join_all(asks).await {
                let items = match reply {
                    Ok(Some(lsp::CompletionResponse::Array(items))) => items,
                    Ok(Some(lsp::CompletionResponse::List(list))) => list.items,
                    _ => continue,
                };
                for item in items {
                    let sort = item.sort_text.clone().unwrap_or_else(|| item.label.clone());
                    sorted.extend(offer(item, &text, start, caret, encoding).map(|offer| (sort, offer)));
                }
            }
            sorted.sort_by(|left, right| (&left.0, &left.1.label).cmp(&(&right.0, &right.1.label)));
            let offers = sorted.into_iter().map(|(_, offer)| offer).collect();
            offered.lock().unwrap().insert(identifier, Offered { request, start, caret, length: text.len_chars(), offers });
            wake();
        });
        self.asking.insert(identifier, task.abort_handle());
    }

    /// After pause, the first of the document's servers that takes the request answers it at
    /// char at; answer makes its reply into slot's.
    fn answer_ask<R, T, F>(
        &self,
        identifier: u64,
        request: u64,
        at: usize,
        pause: Duration,
        slot: Answer<T>,
        answer: impl FnOnce(Reply<R>, OffsetEncoding) -> T + Send + 'static,
        ask: impl Fn(&helix_lsp::Client, lsp::TextDocumentIdentifier, lsp::Position) -> Option<F> + Send + 'static,
    ) -> Option<AbortHandle>
    where
        F: Future<Output = helix_lsp::Result<R>> + Send + 'static,
        R: Send + 'static,
        T: Send + 'static,
    {
        let wake = self.wake;
        let Some(served) = self.documents.get(&identifier) else {
            answered(&slot, request, answer(Reply::Untaken, OffsetEncoding::default()), wake);
            return None;
        };
        let clients: Vec<_> = served.servers.iter().filter(|server| served.opened.contains(server)).filter_map(|server| self.registry.get_by_id(*server)).cloned().collect();
        let text = served.text.clone();
        let document = lsp::TextDocumentIdentifier { uri: served.uri.clone() };
        let task = tokio::spawn(async move {
            tokio::time::sleep(pause).await;
            let mut reply = Reply::Untaken;
            let mut encoding = OffsetEncoding::default();
            for client in &clients {
                let position = pos_to_lsp_pos(&text, at.min(text.len_chars()), client.offset_encoding());
                if let Some(asked) = ask(client, document.clone(), position) {
                    encoding = client.offset_encoding();
                    reply = match asked.await {
                        Ok(said) => Reply::Said(said),
                        Err(error) => Reply::Failed(format!("{} could not answer: {error}", client.name())),
                    };
                    break;
                }
            }
            answered(&slot, request, answer(reply, encoding), wake);
        });
        Some(task.abort_handle())
    }

    /// By languages.toml's formatter when it gives one that is installed, else by the first of
    /// the document's servers that formats, as helix does; in place of any format asked before.
    fn format_ask(&mut self, identifier: u64, request: u64, options: lsp::FormattingOptions) {
        abort(&mut self.asking_format);
        let Some(served) = self.documents.get(&identifier) else {
            answered(&self.formatting, request, Reply::Untaken, self.wake);
            return;
        };
        let before = served.text.clone();
        let path = served.uri.to_file_path().ok();
        let loader = loader();
        let formatter = path.as_deref().and_then(|path| loader.language_for_filename(path)).and_then(|language| loader.language(language).config().formatter.clone());
        if let Some((command, arguments)) = formatter.and_then(|formatter| Some((helix_stdx::env::which(&formatter.command).ok()?, formatter.args))) {
            let folder = path.and_then(|path| path.parent().map(Path::to_path_buf));
            let (slot, wake) = (self.formatting.clone(), self.wake);
            let task = tokio::spawn(async move {
                let reply = match formatter_run(&command, &arguments, folder, &before).await {
                    Ok(after) => Reply::Said(formatted(before, &after)),
                    Err(problem) => Reply::Failed(problem),
                };
                answered(&slot, request, reply, wake);
            });
            self.asking_format = Some(task.abort_handle());
            return;
        }
        let edited = move |reply: Reply<Option<Vec<lsp::TextEdit>>>, encoding| {
            reply.map(|edits| {
                let mut after = before.clone();
                generate_transaction_from_edits(&before, edits.unwrap_or_default(), encoding).apply(&mut after);
                formatted(before, &after)
            })
        };
        self.asking_format = self.answer_ask(identifier, request, 0, Duration::ZERO, self.formatting.clone(), edited, move |client, document, _| {
            client.text_document_formatting(document, options.clone(), None)
        });
    }

    fn completion_cancel(&mut self, identifier: u64) {
        if let Some(asking) = self.asking.remove(&identifier) {
            asking.abort();
        }
    }
}

fn answered<T>(slot: &Answer<T>, request: u64, answer: T, wake: extern "C" fn()) {
    *slot.lock().unwrap() = Some((request, answer));
    wake();
}

/// The changes a diff finds from before to after, so the selection keeps its place though a
/// server replaced the whole text.
fn formatted(before: Rope, after: &Rope) -> Formatted {
    let changes = compare_ropes(&before, after).changes().clone();
    Formatted { before, changes }
}

/// What command prints for text on its stdin, run from folder. It fails on a nonzero exit, past
/// FORMATTER_WAIT, past FORMATTED_CAP, or printing what is not UTF-8; it is killed once dropped.
async fn formatter_run(command: &Path, arguments: &[String], folder: Option<PathBuf>, text: &Rope) -> Result<Rope, String> {
    let name = command.file_name().unwrap_or(command.as_os_str()).to_string_lossy().into_owned();
    let mut process = tokio::process::Command::new(command);
    process.args(arguments).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped()).kill_on_drop(true);
    if let Some(folder) = folder {
        process.current_dir(folder);
    }
    let mut child = process.spawn().map_err(|error| format!("{name} did not start: {error}"))?;
    let (stdin, stdout, stderr) = (child.stdin.take(), child.stdout.take(), child.stderr.take());
    let input = text.to_string();
    let ran = async {
        let written = async move {
            if let Some(mut stdin) = stdin {
                stdin.write_all(input.as_bytes()).await.ok(); // a formatter that stops reading says so by its exit
            }
        };
        let (_, printed, complained) = tokio::join!(written, read_capped(stdout), read_capped(stderr));
        let printed = printed.ok_or_else(|| format!("{name} printed over {} MB", FORMATTED_CAP >> 20))?;
        let status = child.wait().await.map_err(|error| format!("{name}: {error}"))?;
        Ok::<_, String>((status, printed, complained.unwrap_or_default()))
    };
    let (status, printed, complained) = tokio::time::timeout(FORMATTER_WAIT, ran).await.map_err(|_| format!("{name} took over {} seconds", FORMATTER_WAIT.as_secs()))??;
    if !status.success() {
        let complaint = String::from_utf8_lossy(&complained);
        return Err(format!("{name} failed: {}", complaint.lines().find(|line| !line.trim().is_empty()).map_or_else(|| status.to_string(), str::to_string)));
    }
    let printed = String::from_utf8(printed).map_err(|_| format!("{name} printed what is not UTF-8"))?;
    Ok(Rope::from(printed))
}

/// All a pipe gives, none past FORMATTED_CAP.
async fn read_capped(pipe: Option<impl AsyncRead + Unpin>) -> Option<Vec<u8>> {
    let mut read = Vec::new();
    if let Some(pipe) = pipe {
        pipe.take(FORMATTED_CAP + 1).read_to_end(&mut read).await.ok()?;
    }
    (read.len() as u64 <= FORMATTED_CAP).then_some(read)
}

fn abort(asking: &mut Option<AbortHandle>) {
    if let Some(asking) = asking.take() {
        asking.abort();
    }
}

fn definitions(response: lsp::GotoDefinitionResponse) -> Vec<lsp::Location> {
    match response {
        lsp::GotoDefinitionResponse::Scalar(location) => vec![location],
        lsp::GotoDefinitionResponse::Array(locations) => locations,
        lsp::GotoDefinitionResponse::Link(links) => links.into_iter().map(|link| lsp::Location { uri: link.target_uri, range: link.target_selection_range }).collect(),
    }
}

/// Each location's column counted in chars: of the text as its servers have it when it is open,
/// else of its file, read once; as the server gave it when neither is there.
fn places_of(found: Vec<lsp::Location>, encoding: OffsetEncoding, mut texts: HashMap<PathBuf, Rope>) -> Vec<Place> {
    found
        .into_iter()
        .filter_map(|location| {
            let path = location.uri.to_file_path().ok()?;
            let line = location.range.start.line as usize;
            if !texts.contains_key(&path) {
                if let Some(read) = std::fs::metadata(&path).ok().filter(|metadata| metadata.len() <= PLACE_FILE_CAP).and_then(|_| std::fs::read_to_string(&path).ok()) {
                    texts.insert(path.clone(), Rope::from(read));
                }
            }
            let column = texts
                .get(&path)
                .and_then(|text| Some(lsp_pos_to_pos(text, location.range.start, encoding)? - text.line_to_char(line.min(text.len_lines() - 1))))
                .unwrap_or(location.range.start.character as usize);
            Some(Place { path: path.to_string_lossy().into_owned(), line, column })
        })
        .collect()
}

/// Its text, markdown's code fences left out.
fn hover_text(contents: lsp::HoverContents) -> String {
    let marked = |marked: lsp::MarkedString| match marked {
        lsp::MarkedString::String(text) => text,
        lsp::MarkedString::LanguageString(code) => code.value,
    };
    let joined = match contents {
        lsp::HoverContents::Scalar(each) => marked(each),
        lsp::HoverContents::Array(all) => all.into_iter().map(marked).collect::<Vec<_>>().join("\n\n"),
        lsp::HoverContents::Markup(markup) => markup.value,
    };
    joined.lines().filter(|line| !line.trim_start().starts_with("```")).collect::<Vec<_>>().join("\n").trim().to_string()
}

/// Where the word that ends at caret starts.
fn word_start(text: &Rope, caret: usize) -> usize {
    let before = text.slice(..caret).chars_at(caret).reversed().take_while(|character| char_is_word(*character)).count();
    caret - before
}

/// None for an item whose edit falls outside the text.
fn offer(item: lsp::CompletionItem, text: &Rope, start: usize, caret: usize, encoding: OffsetEncoding) -> Option<Offer> {
    let edit = match &item.text_edit {
        Some(lsp::CompletionTextEdit::Edit(edit)) => edit_of(text, edit.range, &edit.new_text, encoding)?,
        Some(lsp::CompletionTextEdit::InsertAndReplace(edit)) => edit_of(text, edit.insert, &edit.new_text, encoding)?,
        None => Edit { from: start, to: caret, text: item.insert_text.clone().unwrap_or_else(|| item.label.clone()) },
    };
    let more = item.additional_text_edits.iter().flatten().map(|each| edit_of(text, each.range, &each.new_text, encoding)).collect::<Option<Vec<_>>>().unwrap_or_default();
    let filter = item.filter_text.clone().unwrap_or_else(|| item.label.clone());
    let detail = item.detail.unwrap_or_default();
    Some(Offer { label: item.label, detail, filter, edit, more })
}

fn edit_of(text: &Rope, range: lsp::Range, new_text: &str, encoding: OffsetEncoding) -> Option<Edit> {
    let range = lsp_range_to_range(text, range, encoding)?;
    Some(Edit { from: range.from(), to: range.to(), text: new_text.to_string() })
}

fn severity(diagnostic: &lsp::Diagnostic) -> HelixSeverity {
    match diagnostic.severity {
        Some(lsp::DiagnosticSeverity::WARNING) => HelixSeverity::Warning,
        Some(lsp::DiagnosticSeverity::INFORMATION) => HelixSeverity::Information,
        Some(lsp::DiagnosticSeverity::HINT) => HelixSeverity::Hint,
        _ => HelixSeverity::Error,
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

    /// The document's changes go first, so the worker asks of the text as it is.
    fn completion_ask(&mut self, document: &mut HelixDocument, command: impl FnOnce(u64, u64, usize) -> Command) {
        self.sync(document);
        let Some(identifier) = document.served().map(|served| served.identifier) else {
            return;
        };
        self.completion_forget(identifier);
        self.requests_given += 1;
        self.asked.insert(identifier, self.requests_given);
        self.send(command(identifier, self.requests_given, document.caret()));
    }

    /// The next request's number, the document's changes sent first; none for one not followed.
    fn request_number(&mut self, document: &mut HelixDocument) -> Option<(u64, u64)> {
        self.sync(document);
        let identifier = document.served()?.identifier;
        self.requests_given += 1;
        Some((identifier, self.requests_given))
    }

    fn places_ask(&mut self, document: &mut HelixDocument, placing: Placing) -> bool {
        let Some((identifier, request)) = self.request_number(document) else {
            return false;
        };
        self.asked_places = Some(request);
        self.send(Command::Places { identifier, request, caret: document.caret(), placing });
        true
    }

    fn completion_forget(&mut self, identifier: u64) {
        self.shown.remove(&identifier);
        self.offered.lock().unwrap().remove(&identifier);
        if self.asked.remove(&identifier).is_some() {
            self.send(Command::CompletionCancel { identifier });
        }
    }

    /// The document's changes since the last send.
    fn sync(&self, document: &mut HelixDocument) {
        let Some(identifier) = document.served().map(|served| served.identifier) else {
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
    let diagnostics = Arc::new(Mutex::new(Diagnostics::new()));
    let worker_diagnostics = diagnostics.clone();
    let offered = Arc::new(Mutex::new(HashMap::new()));
    let worker_offered = offered.clone();
    let places: Answer<Vec<Place>> = Arc::new(Mutex::new(None));
    let worker_places = places.clone();
    let hover: Answer<Option<String>> = Arc::new(Mutex::new(None));
    let worker_hover = hover.clone();
    let formatting: Answer<Reply<Formatted>> = Arc::new(Mutex::new(None));
    let worker_formatting = formatting.clone();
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
            let worker = Worker {
                registry: Registry::new(loader_swap()),
                documents: HashMap::new(),
                messages: worker_messages,
                diagnostics: worker_diagnostics,
                wake,
                said: HashSet::new(),
                offered: worker_offered,
                asking: HashMap::new(),
                places: worker_places,
                asking_places: None,
                hover: worker_hover,
                asking_hover: None,
                formatting: worker_formatting,
                asking_format: None,
            };
            worker.run(received).await;
        });
    });
    if let Err(error) = &worker {
        messages.lock().unwrap().push_back(format!("no language servers: {error}"));
    }
    Box::into_raw(Box::new(HelixLanguageServers {
        commands,
        messages,
        diagnostics,
        worker: worker.ok(),
        identifiers_given: 0,
        handed_out: Vec::new(),
        handed_out_files: Vec::new(),
        handed_out_texts: Vec::new(),
        offered,
        asked: HashMap::new(),
        requests_given: 0,
        shown: HashMap::new(),
        handed_out_offers: Vec::new(),
        places,
        asked_places: None,
        handed_out_places: Vec::new(),
        handed_out_place_paths: Vec::new(),
        hover,
        asked_hover: None,
        handed_out_hover: String::new(),
        formatting,
        asked_format: None,
        handed_out_format_problem: String::new(),
    }))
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
    document.serve(identifier, path.clone());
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
    if let Some(served) = document.served() {
        servers.send(Command::Save { identifier: served.identifier });
    }
}

/// Its servers stop following it; call before `helix_document_close`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_close(servers: *mut HelixLanguageServers, document: *mut HelixDocument) {
    let servers = unsafe { self::servers(servers) };
    let document = unsafe { helix_document::document(document) };
    if let Some(served) = document.unserve() {
        servers.completion_forget(served.identifier);
        servers.send(Command::Close { identifier: served.identifier });
    }
}

/// A completion at the caret from every server of the document that completes, in place of any
/// asked before; `helix_language_servers_completion_take` gives it. Nothing for one not followed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_complete(servers: *mut HelixLanguageServers, document: *mut HelixDocument) {
    let servers = unsafe { self::servers(servers) };
    servers.completion_ask(unsafe { helix_document::document(document) }, |identifier, request, caret| Command::Complete { identifier, request, caret });
}

/// character was just typed before the caret: a completion is asked for, in place of any before,
/// now from the servers it triggers, else after a pause in a word. Nothing for another character.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_typed(servers: *mut HelixLanguageServers, document: *mut HelixDocument, character: u32) {
    let servers = unsafe { self::servers(servers) };
    let Some(character) = char::from_u32(character) else {
        return;
    };
    servers.completion_ask(unsafe { helix_document::document(document) }, |identifier, request, caret| Command::Typed { identifier, request, caret, character });
}

/// The list asked for last, into completion, once it came back; its texts are valid until the
/// next completion call. false while none came back.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_completion_take(servers: *mut HelixLanguageServers, document: *mut HelixDocument, completion: *mut HelixCompletion) -> bool {
    require(!completion.is_null(), "a null completion");
    let servers = unsafe { self::servers(servers) };
    let Some(identifier) = unsafe { helix_document::document(document) }.served().map(|served| served.identifier) else {
        return false;
    };
    let Some(request) = servers.asked.get(&identifier).copied() else {
        return false;
    };
    let mut offered = servers.offered.lock().unwrap();
    if offered.get(&identifier).is_none_or(|arrived| arrived.request != request) {
        return false;
    }
    let arrived = offered.remove(&identifier).unwrap();
    drop(offered);
    servers.asked.remove(&identifier);
    servers.handed_out_offers = arrived.offers.iter().map(|offer| HelixOffer { label: text_of(&offer.label), detail: text_of(&offer.detail), filter: text_of(&offer.filter) }).collect();
    unsafe { *completion = HelixCompletion { start: arrived.start, pointer: servers.handed_out_offers.as_ptr(), length: servers.handed_out_offers.len() } };
    servers.shown.insert(identifier, arrived);
    true
}

/// The taken list's offer at index goes into the text, as one undo step, and the list closes.
/// false, and nothing changes, with no list taken or an index past it.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_completion_accept(servers: *mut HelixLanguageServers, document: *mut HelixDocument, index: usize) -> bool {
    let servers = unsafe { self::servers(servers) };
    let document = unsafe { helix_document::document(document) };
    let Some(identifier) = document.served().map(|served| served.identifier) else {
        return false;
    };
    let Some(shown) = servers.shown.remove(&identifier) else {
        return false;
    };
    let Some(offer) = shown.offers.get(index) else {
        return false;
    };
    let (edits, main_end) = accepted(&shown, offer, document.rope().len_chars());
    document.edits_apply(edits, main_end);
    true
}

/// Its list goes, and any completion asked for is not waited on.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_completion_close(servers: *mut HelixLanguageServers, document: *mut HelixDocument) {
    let servers = unsafe { self::servers(servers) };
    if let Some(served) = unsafe { helix_document::document(document) }.served() {
        servers.completion_forget(served.identifier);
    }
}

/// The offer's edits against the text now, sorted, and where its main edit ends. Only typing at
/// the caret came since the list was asked for, so a position past the caret moves by the
/// change in length. Edits that overlap leave only the main one.
fn accepted(shown: &Offered, offer: &Offer, length: usize) -> (Vec<(usize, usize, Tendril)>, usize) {
    let shift = length as isize - shown.length as isize;
    let moved = |at: usize, typed_before: bool| {
        let past = at > shown.caret || (typed_before && at == shown.caret);
        let at = if past { (at as isize + shift).max(0) as usize } else { at };
        at.min(length)
    };
    let placed = |edit: &Edit| {
        let from = moved(edit.from, false);
        (from, moved(edit.to, true).max(from), Tendril::from(edit.text.as_str()))
    };
    let main = placed(&offer.edit);
    let main_end = main.1;
    let mut edits: Vec<_> = offer.more.iter().map(placed).collect();
    edits.push(main.clone());
    edits.sort_by_key(|(from, to, _)| (*from, *to));
    if !edits.windows(2).all(|pair| pair[0].1 <= pair[1].0) {
        edits = vec![main];
    }
    (edits, main_end)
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

fn text_of(text: &str) -> HelixText {
    HelixText { pointer: text.as_ptr(), length: text.len() }
}

/// The document's diagnostics, in order of where they start, against its text now: a server's
/// lines and columns are mapped by its encoding, held to the text. Valid until the next call that
/// hands out diagnostics. None for a document not followed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_diagnostics(servers: *mut HelixLanguageServers, document: *mut HelixDocument) -> HelixDiagnostics {
    let servers = unsafe { self::servers(servers) };
    let document = unsafe { helix_document::document(document) };
    let rope = document.rope();
    let mut found: Vec<(usize, HelixSeverity, String)> = Vec::new();
    if let Some(served) = document.served() {
        for published in servers.diagnostics.lock().unwrap().get(&served.path).into_iter().flatten() {
            for diagnostic in &published.diagnostics {
                let start = lsp_pos_to_pos(&rope, diagnostic.range.start, published.encoding).unwrap_or(rope.len_chars());
                found.push((start, severity(diagnostic), diagnostic.message.clone()));
            }
        }
    }
    found.sort_by_key(|(start, severity, _)| (*start, *severity));
    servers.handed_out_texts = found.iter().map(|(_, _, message)| message.clone()).collect();
    servers.handed_out = found
        .iter()
        .zip(&servers.handed_out_texts)
        .map(|((start, severity, _), message)| {
            let line = rope.char_to_line(*start);
            HelixDiagnostic { line, column: start - rope.line_to_char(line), severity: *severity, message: text_of(message) }
        })
        .collect();
    HelixDiagnostics { pointer: servers.handed_out.as_ptr(), length: servers.handed_out.len() }
}

/// Every file's diagnostics, open or not, by path and then line. Valid until the next call that
/// hands out diagnostics.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_file_diagnostics(servers: *mut HelixLanguageServers) -> HelixFileDiagnostics {
    let servers = unsafe { self::servers(servers) };
    let mut found: Vec<(String, usize, HelixSeverity, String)> = Vec::new();
    for (path, file) in servers.diagnostics.lock().unwrap().iter() {
        for diagnostic in file.iter().flat_map(|published| &published.diagnostics) {
            found.push((path.to_string_lossy().into_owned(), diagnostic.range.start.line as usize, severity(diagnostic), diagnostic.message.clone()));
        }
    }
    found.sort_by(|left, right| (&left.0, left.1, left.2).cmp(&(&right.0, right.1, right.2)));
    servers.handed_out_texts = found.iter().flat_map(|(path, _, _, message)| [path.clone(), message.clone()]).collect();
    servers.handed_out_files = found
        .iter()
        .zip(servers.handed_out_texts.chunks(2))
        .map(|((_, line, severity, _), texts)| HelixFileDiagnostic { path: text_of(&texts[0]), line: *line, severity: *severity, message: text_of(&texts[1]) })
        .collect();
    HelixFileDiagnostics { pointer: servers.handed_out_files.as_ptr(), length: servers.handed_out_files.len() }
}

/// The answer to the request asked last, once it came; one to an older request stays unread.
fn answer_take<T>(slot: &Answer<T>, asked: &mut Option<u64>) -> Option<T> {
    let request = (*asked)?;
    let mut slot = slot.lock().unwrap();
    if slot.as_ref().is_none_or(|(answered, _)| *answered != request) {
        return None;
    }
    *asked = None;
    slot.take().map(|(_, answer)| answer)
}

/// The definitions of the name at the caret are asked for, in place of any places asked before;
/// `helix_language_servers_places_take` gives them. false for a document not followed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_definition(servers: *mut HelixLanguageServers, document: *mut HelixDocument) -> bool {
    let servers = unsafe { self::servers(servers) };
    servers.places_ask(unsafe { helix_document::document(document) }, Placing::Definition)
}

/// Its references, its declaration with them, as `helix_language_servers_definition`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_references(servers: *mut HelixLanguageServers, document: *mut HelixDocument) -> bool {
    let servers = unsafe { self::servers(servers) };
    servers.places_ask(unsafe { helix_document::document(document) }, Placing::References)
}

/// The places asked for last, into places, once they came: none when no server found any. Valid
/// until the next take. false while they have not come.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_places_take(servers: *mut HelixLanguageServers, places: *mut HelixPlaces) -> bool {
    require(!places.is_null(), "null places");
    let servers = unsafe { self::servers(servers) };
    let Some(found) = answer_take(&servers.places, &mut servers.asked_places) else {
        return false;
    };
    servers.handed_out_place_paths = found.iter().map(|place| place.path.clone()).collect();
    servers.handed_out_places = found.iter().zip(&servers.handed_out_place_paths).map(|(place, path)| HelixPlace { path: text_of(path), line: place.line, column: place.column }).collect();
    unsafe { *places = HelixPlaces { pointer: servers.handed_out_places.as_ptr(), length: servers.handed_out_places.len() } };
    true
}

/// What its servers say of the name at char at, asked for after a pause, in place of any hover
/// asked before; `helix_language_servers_hover_take` gives it. Nothing for a document not followed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_hover(servers: *mut HelixLanguageServers, document: *mut HelixDocument, at: usize) {
    let servers = unsafe { self::servers(servers) };
    let Some((identifier, request)) = servers.request_number(unsafe { helix_document::document(document) }) else {
        return;
    };
    servers.asked_hover = Some(request);
    servers.send(Command::Hover { identifier, request, at });
}

/// The hover asked for last, into text, once it came with something to show. Valid until the
/// next take. false while it has not come, and when it said nothing.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_hover_take(servers: *mut HelixLanguageServers, text: *mut HelixText) -> bool {
    require(!text.is_null(), "a null text");
    let servers = unsafe { self::servers(servers) };
    let Some(Some(said)) = answer_take(&servers.hover, &mut servers.asked_hover) else {
        return false;
    };
    servers.handed_out_hover = said;
    unsafe { *text = text_of(&servers.handed_out_hover) };
    true
}

/// The hover asked for is not waited on.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_hover_close(servers: *mut HelixLanguageServers) {
    let servers = unsafe { self::servers(servers) };
    if servers.asked_hover.take().is_some() {
        servers.send(Command::HoverCancel);
    }
}

/// The text is formatted, in place of any format asked before: by languages.toml's formatter when
/// it gives one that is installed, else by the first of its servers that formats, with indent's
/// unit when the text has none of its own; `helix_language_servers_format_take` applies it. false
/// for a document not followed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_format(servers: *mut HelixLanguageServers, document: *mut HelixDocument, indent: HelixIndent) -> bool {
    let servers = unsafe { self::servers(servers) };
    let document = unsafe { helix_document::document(document) };
    let (style, tab_width) = document.indent_style(&loader(), indent);
    let tab_size = match style {
        IndentStyle::Spaces(width) => width as u32,
        IndentStyle::Tabs => tab_width as u32,
    };
    let options = lsp::FormattingOptions { tab_size, insert_spaces: matches!(style, IndentStyle::Spaces(_)), ..Default::default() };
    let Some((identifier, request)) = servers.request_number(document) else {
        return false;
    };
    servers.asked_format = Some(request);
    servers.send(Command::Format { identifier, request, options });
    true
}

/// The format asked for last, once it came, into formatting: Formatted once applied to the text as
/// one undo step, the selection kept in place; Failed, with problem, when its formatter failed or
/// the text changed since. problem is valid until the next take. false while it has not come.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_format_take(servers: *mut HelixLanguageServers, document: *mut HelixDocument, formatting: *mut HelixFormatting, problem: *mut HelixText) -> bool {
    require(!formatting.is_null(), "a null formatting");
    require(!problem.is_null(), "a null problem");
    let servers = unsafe { self::servers(servers) };
    let document = unsafe { helix_document::document(document) };
    let Some(reply) = answer_take(&servers.formatting, &mut servers.asked_format) else {
        return false;
    };
    let taken = match reply {
        Reply::Untaken => HelixFormatting::Unformatted,
        Reply::Said(formatted) if formatted.before == document.rope() => {
            document.changes_apply(formatted.changes);
            HelixFormatting::Formatted
        }
        Reply::Said(_) => {
            servers.handed_out_format_problem = "not formatted: the text changed while it was formatted".to_string();
            HelixFormatting::Failed
        }
        Reply::Failed(failure) => {
            servers.handed_out_format_problem = failure;
            HelixFormatting::Failed
        }
    };
    unsafe { *formatting = taken };
    if taken == HelixFormatting::Failed {
        unsafe { *problem = text_of(&servers.handed_out_format_problem) };
    }
    true
}

/// Whether languages.toml's auto-format asks for the text to be formatted as it is saved. false
/// for a document not followed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn helix_language_servers_formats_on_save(document: *mut HelixDocument) -> bool {
    let document = unsafe { helix_document::document(document) };
    let Some(served) = document.served() else {
        return false;
    };
    let loader = loader();
    loader.language_for_filename(&served.path).is_some_and(|language| loader.language(language).config().auto_format)
}
