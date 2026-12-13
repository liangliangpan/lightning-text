// Called in WebKit's isolated client world. The source and CSS arrive as
// function arguments, never interpolated into JavaScript or the shell.
const markdown = stylesheet !== null;
const html = markdown ? globalThis.marked.parse(source, {gfm: true}) : source;
const clean = globalThis.DOMPurify.sanitize(html, {
    WHOLE_DOCUMENT: true,
    RETURN_DOM: true,
    USE_PROFILES: {html: true},
    ADD_TAGS: markdown ? [] : ["link"],
    FORBID_TAGS: ["base", "meta", "script", "iframe", "object", "embed", "form",
                  "audio", "video", "source", "track", "template", "noscript",
                  ...(markdown ? ["style", "link"] : [])],
    FORBID_ATTR: ["autofocus", "contenteditable", "download", "ping", "srcset",
                  "target", "action", "formaction", "background"]
});

// The scheme handler only serves files below the document directory.
// Reject remote links here as well as in CSP and the navigation delegate.
function local(value) {
    if (!value) return false;
    try {
        const url = new URL(value, document.baseURI);
        return url.protocol === "lightning-preview:" && url.host === "local";
    } catch { return false; }
}

for (const link of clean.querySelectorAll("link")) {
    if (link.rel.toLowerCase() !== "stylesheet" || !local(link.getAttribute("href"))) link.remove();
}
for (const node of clean.querySelectorAll("[src]")) {
    const src = node.getAttribute("src");
    if (node.localName !== "img" || !(local(src) || /^data:image\//i.test(src))) node.removeAttribute("src");
}
for (const link of clean.querySelectorAll("a[href], area[href]")) {
    if (!link.getAttribute("href").startsWith("#")) link.removeAttribute("href");
}
for (const control of clean.querySelectorAll("input,button,textarea,select")) control.disabled = true;

const body = clean.querySelector("body");
const offset = window.scrollY, leftOffset = window.scrollX;
if (markdown) {
    if (!document.head.querySelector("style")) {
        const style = document.createElement("style");
        style.textContent = stylesheet + '\n' +
            'body.markdown-body { margin: 0 auto; max-width: 980px; padding: clamp(16px, 5vw, 48px); box-sizing: border-box; }';
        document.head.append(style);
    }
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
    for (const node of document.head.querySelectorAll("style,link")) node.remove();
    for (const name of document.documentElement.getAttributeNames()) document.documentElement.removeAttribute(name);
    for (const attr of clean.attributes) document.documentElement.setAttribute(attr.name, attr.value);
    for (const node of clean.querySelectorAll("head style, head link")) document.head.append(node);
}
document.body.replaceWith(body);
if (offset || leftOffset) window.scrollTo(leftOffset, offset);
