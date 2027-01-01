#if os(iOS)
import Foundation

/// The page a computer's browser loads from Wi-Fi Transfer: PIN entry, drag and drop, progress, file list.
enum WiFiTransferPage {
    static var html: String {
        let accepted = WiFiTransferServer.acceptedExtensions.sorted().map { "\"\($0)\"" }.joined(separator: ",")
        let acceptAttribute = WiFiTransferServer.acceptedExtensions.sorted().map { ".\($0)" }.joined(separator: ",")
        return template
            .replacingOccurrences(of: "__ACCEPTED__", with: accepted)
            .replacingOccurrences(of: "__ACCEPT_ATTR__", with: acceptAttribute)
            .replacingOccurrences(of: "__MAX_PINS__", with: String(WiFiTransferServer.maxWrongPINs))
    }

    private static let template = #"""
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Cassette Wi-Fi Transfer</title>
<style>
  :root { color-scheme: light dark; --accent: #e0533d; --muted: #8a8a8e; --card: rgba(127,127,127,.08); --line: rgba(127,127,127,.25); }
  * { box-sizing: border-box; }
  body { margin: 0; font: 15px/1.45 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; display: flex; justify-content: center; }
  main { width: min(640px, 100% - 32px); padding: 48px 0; }
  h1 { font-size: 26px; margin: 0 0 4px; }
  p.lead { color: var(--muted); margin: 0 0 28px; }
  .card { background: var(--card); border-radius: 14px; padding: 20px; margin-bottom: 20px; }
  input[type=text] { font: 600 28px/1 ui-monospace, Menlo, monospace; letter-spacing: .3em; width: 9.5em; padding: 10px 12px; border-radius: 10px; border: 1px solid var(--line); background: transparent; color: inherit; }
  button { font: inherit; font-weight: 600; padding: 10px 18px; border-radius: 10px; border: 0; background: var(--accent); color: #fff; cursor: pointer; }
  button.secondary { background: transparent; color: var(--accent); padding: 0; }
  .error { color: #d63a2f; min-height: 1.4em; margin: 10px 0 0; }
  #drop { border: 2px dashed var(--line); border-radius: 14px; padding: 40px 20px; text-align: center; transition: .15s; }
  #drop.over { border-color: var(--accent); background: rgba(224,83,61,.08); }
  #drop strong { display: block; font-size: 18px; margin-bottom: 6px; }
  #drop span { color: var(--muted); }
  ul { list-style: none; padding: 0; margin: 0; }
  li { padding: 10px 0; border-bottom: 1px solid var(--line); }
  li:last-child { border-bottom: 0; }
  .row { display: flex; justify-content: space-between; gap: 12px; }
  .name { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .meta { color: var(--muted); white-space: nowrap; font-variant-numeric: tabular-nums; }
  .bar { height: 4px; border-radius: 2px; background: var(--line); margin-top: 6px; overflow: hidden; }
  .bar > div { height: 100%; width: 0; background: var(--accent); transition: width .2s; }
  .done .meta { color: #2e9d4f; }
  .failed .meta { color: #d63a2f; }
  h2 { font-size: 15px; margin: 0 0 8px; color: var(--muted); font-weight: 600; text-transform: uppercase; letter-spacing: .04em; }
  [hidden] { display: none !important; }
</style>
</head>
<body>
<main>
  <h1>Cassette Wi-Fi Transfer</h1>
  <p class="lead">Add songs to Cassette from this computer. Keep the Wi-Fi Transfer screen open on your iPhone or iPad.</p>

  <section id="login" class="card">
    <form id="pinForm">
      <label for="pin">Enter the PIN shown in Cassette</label><br><br>
      <input id="pin" type="text" inputmode="numeric" autocomplete="off" maxlength="6" pattern="[0-9]{6}" required autofocus>
      <button type="submit">Connect</button>
      <p class="error" id="pinError"></p>
    </form>
  </section>

  <section id="app" hidden>
    <div id="drop" class="card">
      <strong>Drop songs here</strong>
      <span>MP3, AAC, ALAC, FLAC, WAV, AIFF, or an album as a ZIP</span><br><br>
      <button type="button" id="choose">Choose Files…</button>
      <input id="files" type="file" multiple accept="__ACCEPT_ATTR__" hidden>
    </div>
    <div class="card" id="queueCard" hidden>
      <h2>Uploading</h2>
      <ul id="queue"></ul>
    </div>
    <div class="card">
      <h2>Added to Cassette</h2>
      <ul id="received"><li class="meta">Nothing yet.</li></ul>
    </div>
    <p class="error" id="appError"></p>
  </section>
</main>
<script>
"use strict";
const accepted = new Set([__ACCEPTED__]);
let pin = sessionStorage.getItem("cassettePIN") || "";
const queue = [];
let uploading = false;

const $ = (id) => document.getElementById(id);
const size = (bytes) => {
  const units = ["B", "KB", "MB", "GB"];
  let i = 0;
  while (bytes >= 1000 && i < units.length - 1) { bytes /= 1000; i++; }
  return (i ? bytes.toFixed(1) : bytes) + " " + units[i];
};
const ext = (name) => (name.includes(".") ? name.split(".").pop().toLowerCase() : "");

function el(tag, cls, text) {
  const node = document.createElement(tag);
  if (cls) node.className = cls;
  if (text !== undefined) node.textContent = text;
  return node;
}

async function refresh() {
  const response = await fetch("/api/files", { headers: { "X-Cassette-PIN": pin } });
  if (response.status === 401 || response.status === 403) {
    showLogin(response.status === 403
      ? "Too many wrong PINs. Start Wi-Fi Transfer again in Cassette."
      : "That PIN isn’t right. You have __MAX_PINS__ tries in all.");
    return false;
  }
  const data = await response.json();
  const list = $("received");
  list.replaceChildren();
  if (!data.files.length) list.append(el("li", "meta", "Nothing yet."));
  for (const file of data.files.slice().reverse()) {
    const item = el("li", "row done");
    item.append(el("span", "name", file.name), el("span", "meta", size(file.size)));
    list.append(item);
  }
  return true;
}

function showLogin(message) {
  sessionStorage.removeItem("cassettePIN");
  $("app").hidden = true;
  $("login").hidden = false;
  $("pinError").textContent = message || "";
}

async function connect() {
  try {
    if (await refresh()) {
      sessionStorage.setItem("cassettePIN", pin);
      $("login").hidden = true;
      $("app").hidden = false;
    }
  } catch (e) {
    showLogin("Can’t reach Cassette. Is Wi-Fi Transfer still open?");
  }
}

$("pinForm").addEventListener("submit", (event) => {
  event.preventDefault();
  pin = $("pin").value.trim();
  connect();
});

function enqueue(files) {
  for (const file of files) {
    const row = el("li");
    const top = el("div", "row");
    const meta = el("span", "meta", "Waiting");
    top.append(el("span", "name", file.name), meta);
    const bar = el("div", "bar");
    const fill = el("div");
    bar.append(fill);
    row.append(top, bar);
    $("queue").append(row);
    $("queueCard").hidden = false;
    if (!accepted.has(ext(file.name))) {
      row.className = "failed";
      meta.textContent = "Not a song Cassette plays";
      bar.remove();
      continue;
    }
    queue.push({ file, row, meta, fill, bar });
  }
  next();
}

function next() {
  if (uploading || !queue.length) return;
  uploading = true;
  const job = queue.shift();
  const xhr = new XMLHttpRequest();
  xhr.open("POST", "/api/upload?name=" + encodeURIComponent(job.file.name));
  xhr.setRequestHeader("X-Cassette-PIN", pin);
  xhr.setRequestHeader("Content-Type", "application/octet-stream");
  xhr.upload.onprogress = (event) => {
    if (!event.lengthComputable) return;
    const fraction = event.loaded / event.total;
    job.fill.style.width = (fraction * 100).toFixed(1) + "%";
    job.meta.textContent = size(event.loaded) + " of " + size(event.total);
  };
  const finish = (ok, message) => {
    job.row.className = ok ? "done" : "failed";
    job.meta.textContent = message;
    job.bar.remove();
    uploading = false;
    if (ok) refresh().catch(() => {});
    next();
  };
  xhr.onload = () => {
    if (xhr.status === 201) return finish(true, "Added");
    if (xhr.status === 401 || xhr.status === 403) { finish(false, "Wrong PIN"); return showLogin(); }
    let message = "Failed";
    try { message = JSON.parse(xhr.responseText).error || message; } catch (e) {}
    finish(false, message);
  };
  xhr.onerror = () => finish(false, "Connection lost");
  xhr.send(job.file);
}

const drop = $("drop");
["dragenter", "dragover"].forEach((type) => document.addEventListener(type, (event) => {
  event.preventDefault();
  drop.classList.add("over");
}));
["dragleave", "drop"].forEach((type) => document.addEventListener(type, (event) => {
  event.preventDefault();
  if (type === "drop" || event.target === document.documentElement) drop.classList.remove("over");
}));
document.addEventListener("drop", (event) => {
  if (!$("app").hidden && event.dataTransfer) enqueue(event.dataTransfer.files);
});
$("choose").addEventListener("click", () => $("files").click());
$("files").addEventListener("change", (event) => { enqueue(event.target.files); event.target.value = ""; });

if (pin) connect();
</script>
</body>
</html>
"""#
}
#endif
