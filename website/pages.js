// The nav's tabs show one page at a time; without scripts every page shows.
const pages = ["home", "workflow", "applications", "download"];

function showPage(name) {
  for (const page of pages) {
    document.getElementById(page).hidden = page !== name;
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
