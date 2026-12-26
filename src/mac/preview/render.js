// Called in WebKit's isolated client world. The source and CSS arrive as
// function arguments, never interpolated into JavaScript or the shell.
if (diagram) {
    // Keep the raw buffer as text, including incomplete or oversized diagrams.
    const pre = document.createElement("pre");
    pre.textContent = source;
    document.body.className = "lt-diagram-preview";
    document.body.replaceChildren(pre);
    globalThis.LTGraphics?.attach(pre, "mermaid", source);
    return;
}
if (svg) {
    // Keep the source in an image context, outside the page's DOM. Live
    // preview also uses the current buffer, including unsaved changes.
    const image = new Image();
    const url = URL.createObjectURL(new Blob([source], {type: "image/svg+xml;charset=utf-8"}));
    image.onload = image.onerror = () => URL.revokeObjectURL(url);
    image.alt = imageError;
    image.style.cssText = "max-width:100%;max-height:calc(100vh - 48px);object-fit:contain";
    document.body.style.cssText = "margin:0;padding:24px;box-sizing:border-box;height:100vh;display:grid;grid-template-columns:minmax(0,1fr);place-items:center;background:white;color:#333";
    image.src = url;
    document.body.replaceChildren(image);
    return;
}

const markdown = stylesheet !== null;
let parser = globalThis.marked;
if (markdown && globalThis.LTGraphics && /<svg[\s>]/i.test(source)) {
    if (!globalThis.svgMarkdown) {
        globalThis.svgMarkdown = new globalThis.marked.Marked();
        LTGraphics.install(globalThis.svgMarkdown);
    }
    parser = globalThis.svgMarkdown;
}
const html = markdown ? parser.parse(source, {gfm: true}) : source;
const clean = globalThis.DOMPurify.sanitize(html, {
    WHOLE_DOCUMENT: true,
    RETURN_DOM: true,
    USE_PROFILES: {html: true},
    ADD_TAGS: ["link"],
    ALLOWED_URI_REGEXP: /^(?:(?:https?|file|mailto):|[^:/?#]*(?:[/?#]|$))/i,
    FORBID_TAGS: ["base", "meta", "script", "iframe", "object", "embed", "form",
                  "audio", "video", "source", "track", "template", "noscript"],
    FORBID_ATTR: ["autofocus", "contenteditable", "download", "ping", "srcset",
                  "target", "action", "formaction", "background", "referrerpolicy"]
});

// Keep relative references intact. Map explicit file URLs to the same
// scheme as the document and give protocol-relative web links an HTTPS base.
function resolve(node, attr, link = false) {
    const value = node.getAttribute(attr)?.trim();
    if (!value) return false;
    try {
        const url = new URL(value.startsWith("//") ? "https:" + value : value, document.baseURI);
        if (url.protocol === "file:" && !url.host) {
            node.setAttribute(attr, "lightning-preview://local" + url.pathname + url.search + url.hash);
            return true;
        }
        if (url.protocol === "http:" || url.protocol === "https:") {
            node.setAttribute(attr, url.href);
            return true;
        }
        if (link && url.protocol === "mailto:") return true;
        return url.protocol === "lightning-preview:" && url.host === "local";
    } catch { return false; }
}

for (const link of clean.querySelectorAll("link")) {
    if (link.rel.toLowerCase() !== "stylesheet" || !resolve(link, "href")) link.remove();
}
for (const node of clean.querySelectorAll("[src]")) {
    const src = node.getAttribute("src");
    if (node.localName !== "img" || !(/^data:image\//i.test(src) || resolve(node, "src"))) node.removeAttribute("src");
}
for (const link of clean.querySelectorAll("a[href], area[href]")) {
    if (!resolve(link, "href", true)) link.removeAttribute("href");
}
for (const control of clean.querySelectorAll("input,button,textarea,select")) control.disabled = true;

const body = clean.querySelector("body");
if (markdown) globalThis.resetPreviewTable();
const offset = window.scrollY, leftOffset = window.scrollX;
for (const node of document.head.querySelectorAll("style,link")) {
    if (node !== globalThis.markdownStyle && node !== globalThis.ltGraphicStyle) node.remove();
}
if (markdown) {
    body.className = "markdown-body";
    for (const box of body.querySelectorAll('li > input[type="checkbox"]:first-child')) {
        box.parentElement.classList.add("task-list-item");
        box.classList.add("task-list-item-checkbox");
    }
    const ids = new Set();
    for (const heading of body.querySelectorAll("h1,h2,h3,h4,h5,h6")) {
        const base = heading.id || heading.textContent.trim().toLowerCase()
            .replace(/[^\p{Letter}\p{Number}\p{Mark}_\s-]/gu, "").replace(/\s/g, "-");
        let id = base;
        for (let i = 1; ids.has(id); ++i) id = base + "-" + i;
        heading.id = id;
        ids.add(id);
    }
} else {
    for (const name of document.documentElement.getAttributeNames()) document.documentElement.removeAttribute(name);
    for (const attr of clean.attributes) document.documentElement.setAttribute(attr.name, attr.value);
}
for (const node of clean.querySelectorAll("head style, head link")) document.head.append(node);
document.body.replaceWith(body);
if (markdown) {
    body.append(globalThis.previewControls);
    globalThis.LTGraphics?.enhance(body);
}
if (offset || leftOffset) window.scrollTo(leftOffset, offset);
