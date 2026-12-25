// The nav's tabs show one page at a time; without scripts every page shows.
// A section's id is not its hash, or the browser scrolls to it on load.
const pages = ["home", "gallery", "applications", "download"];

function showPage(name) {
  for (const page of pages) {
    document.getElementById("page-" + page).hidden = page !== name;
    document.getElementById("tab-" + page).setAttribute("aria-selected", String(page === name));
  }
  history.replaceState(null, "", "#" + name);
}

for (const button of document.querySelectorAll("[data-page]")) {
  button.addEventListener("click", () => {
    showPage(button.dataset.page);
    window.scrollTo(0, 0);
  });
}
const linked = location.hash.slice(1);
showPage(pages.includes(linked) ? linked : "home");

// A shot opens full size in a dialog over the page; a click, Escape or Enter closes it.
const viewer = document.createElement("dialog");
viewer.className = "viewer";
const viewed = document.createElement("img");
viewed.alt = "";
viewer.append(viewed);
document.body.append(viewer);
viewer.addEventListener("click", () => viewer.close());
viewer.addEventListener("keydown", (event) => { if (event.key === "Enter") viewer.close(); });

for (const shot of document.querySelectorAll(".shot img")) {
  const open = () => {
    if (!shot.naturalWidth) return; // not there yet: the placeholder text stays
    viewed.src = shot.currentSrc || shot.src;
    viewer.showModal();
  };
  shot.tabIndex = 0;
  shot.setAttribute("role", "button");
  shot.setAttribute("aria-label", "open " + shot.parentElement.textContent.trim().replace(/^screenshot: /, ""));
  shot.addEventListener("click", open);
  shot.addEventListener("keydown", (event) => { if (event.key === "Enter" || event.key === " ") { event.preventDefault(); open(); } });
}

// The newest commits, from GitHub on each load; if it does not answer, the link in the page stays.
async function showChanges() {
  const response = await fetch("https://api.github.com/repos/cornucopia-desktop/cornucopia/commits?per_page=4");
  if (!response.ok) return;
  const rows = (await response.json()).map(({ sha, html_url, commit }) => {
    const date = document.createElement("span");
    date.className = "dim";
    date.textContent = commit.committer.date.slice(0, 10);
    const link = document.createElement("a");
    link.href = html_url;
    link.textContent = sha.slice(0, 7);
    const row = document.createElement("li");
    row.append(date, " ", link, document.createElement("br"), commit.message.split("\n")[0]);
    return row;
  });
  document.querySelector("#changes ul").replaceChildren(...rows);
}
showChanges().catch(() => {});
