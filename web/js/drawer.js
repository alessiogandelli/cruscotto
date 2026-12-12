/* Right-side drawer used for process and service details. */

import { icon } from "./components.js";

let current = null;

export function closeDrawer() {
  if (!current) return;
  document.removeEventListener("keydown", current.onKey);
  current.backdrop.remove();
  current.root.remove();
  current = null;
}

export function openDrawer({ title = "", subtitle = "", body = "", actions = "" } = {}) {
  closeDrawer();
  const backdrop = document.createElement("div");
  backdrop.className = "drawer-backdrop";
  const root = document.createElement("aside");
  root.className = "drawer";
  root.setAttribute("role", "dialog");
  root.setAttribute("aria-modal", "true");
  root.innerHTML = `
    <div class="drawer-head">
      <div style="min-width:0">
        <h3></h3>
        <p></p>
      </div>
      <div class="drawer-actions" style="margin-left:auto;display:flex;align-items:center;gap:4px">${actions}</div>
      <button class="icon-btn" data-close title="Close" aria-label="Close">${icon("close", 14)}</button>
    </div>
    <div class="drawer-body"></div>`;
  root.querySelector("h3").textContent = title;
  root.querySelector("p").textContent = subtitle;
  root.querySelector(".drawer-body").innerHTML = body;

  const onKey = (event) => {
    if (event.key === "Escape") closeDrawer();
  };
  root.querySelector("[data-close]").addEventListener("click", closeDrawer);
  backdrop.addEventListener("click", closeDrawer);
  document.addEventListener("keydown", onKey);
  document.body.append(backdrop, root);

  current = { backdrop, root, onKey };
  return {
    root,
    head: root.querySelector(".drawer-head"),
    body: root.querySelector(".drawer-body"),
    actions: root.querySelector(".drawer-actions"),
    close: closeDrawer,
  };
}

export function setDrawerBody(handle, html) {
  if (!handle) return;
  handle.body.innerHTML = html;
}
