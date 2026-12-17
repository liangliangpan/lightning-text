// Installed once in WebKit's isolated world, only for Markdown. Keep the
// controls outside the sanitized content and reuse them on live updates.
(() => {
    const root = document.documentElement;
    const style = document.createElement("style");
    const readingWidth = 980;
    style.textContent = stylesheet + `
        body.markdown-body { margin: 0 auto; max-width: ${readingWidth}px; padding: clamp(16px, 5vw, 48px); box-sizing: border-box; }
        body.markdown-body > :nth-last-child(2) { margin-bottom: 0 !important; }
        html.lt-wide body.markdown-body { max-width: none; }
        .markdown-body .lt-actions { display: contents; }
        .markdown-body .lt-actions > button:enabled {
            display: grid; place-items: center; position: fixed; z-index: 2;
            width: 32px; height: 32px; padding: 0;
            appearance: none; cursor: pointer; color: var(--fgColor-muted);
            background: var(--bgColor-default); border: 1px solid var(--borderColor-default);
            border-radius: 9px; box-shadow: 0 1px 4px #0001;
        }
        .markdown-body .lt-actions > button:enabled:is(:hover,:focus-visible) {
            background: var(--bgColor-muted); color: var(--fgColor-accent);
        }
        .markdown-body .lt-actions > button:enabled:active { background: var(--bgColor-neutral-muted); }
        .markdown-body .lt-actions > .lt-width:enabled { display: none; top: 12px; right: 12px; }
        @media screen and (min-width: ${readingWidth + 1}px) {
            html:not(.lt-table-open) .markdown-body .lt-actions > .lt-width:enabled { display: grid; }
        }
        .markdown-body .lt-actions > button[hidden] { display: none !important; }
        html.lt-table-open { overflow: hidden; }
        .markdown-body .lt-table-sheet {
            position: fixed; inset: 0; z-index: 2147483647;
            display: flex; flex-direction: column; margin: 0; box-sizing: border-box;
            background: var(--bgColor-default); color: var(--fgColor-default);
        }
        .markdown-body .lt-table-bar {
            display: flex; flex: none; align-items: center; gap: 9px;
            height: 48px; padding: 0 12px 0 18px; font-size: 14px; font-weight: 600;
            border-bottom: 1px solid var(--borderColor-default);
        }
        .markdown-body .lt-table-bar > svg { flex: none; color: var(--fgColor-muted); }
        .markdown-body .lt-table-bar > span { white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
        .markdown-body .lt-table-bar > .lt-table-close:enabled { position: static; margin-left: auto; flex: none; }
        .markdown-body .lt-table-scroll {
            flex: 1; min-height: 0; min-width: 0; overflow: auto; overscroll-behavior: contain;
            outline: none;
        }
        .markdown-body .lt-table-scroll > table {
            display: table; width: 100%; max-width: none; overflow: visible; margin: 0;
        }
        .markdown-body .lt-table-scroll > table > thead > tr > th {
            position: sticky; top: 0; z-index: 1; background: var(--bgColor-muted);
            box-shadow: inset 0 -1px var(--borderColor-default);
        }
        .lt-table-scroll::-webkit-scrollbar { width: 14px; height: 14px; background: var(--bgColor-muted); }
        .lt-table-scroll::-webkit-scrollbar-thumb {
            border: 3px solid transparent; border-radius: 8px; background: var(--fgColor-muted); background-clip: padding-box;
        }
        .lt-table-scroll::-webkit-scrollbar-corner { background: var(--bgColor-muted); }
    `;
    document.head.append(style);
    globalThis.markdownStyle = style;

    const actions = document.createElement("div");
    actions.className = "lt-actions";
    globalThis.previewControls = actions;
    const svg = '<svg aria-hidden="true" width="18" height="18" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><path/></svg>';
    function button(name, parent) {
        const el = document.createElement("button");
        el.type = "button";
        el.className = name;
        el.innerHTML = svg;
        parent.append(el);
        return el;
    }
    function label(el, text, collapse) {
        el.title = text;
        el.setAttribute("aria-label", text);
        el.firstChild.firstChild.setAttribute("d", collapse ? "M17 3l-6 6m0-5v5h5M3 17l6-6m-5 0h5v5"
                                                           : "M11 9l6-6m-5 0h5v5M9 11l-6 6m0-5v5h5");
    }
    const width = button("lt-width", actions);
    const expand = button("lt-table-expand", actions);
    expand.hidden = true;
    const sheet = document.createElement("section");
    sheet.className = "lt-table-sheet";
    sheet.setAttribute("role", "dialog");
    sheet.setAttribute("aria-modal", "true");
    const bar = document.createElement("div");
    bar.className = "lt-table-bar lt-actions";
    bar.innerHTML = svg + "<span></span>";
    bar.firstChild.firstChild.setAttribute("d", "M3 3h14v14H3zM3 8h14M8 8v9");
    const caption = bar.lastChild;
    const close = button("lt-table-close", bar);
    const scroller = document.createElement("div");
    scroller.className = "lt-table-scroll";
    scroller.tabIndex = 0;
    sheet.append(bar, scroller);
    globalThis.setControlLabels = labels => {
        const wide = root.classList.contains("lt-wide");
        label(width, labels[wide ? 1 : 0], wide);
        label(expand, labels[2], false);
        label(close, labels[3], true);
        caption.textContent = labels[4];
        sheet.setAttribute("aria-label", labels[4]);
        controlLabels = labels;
    };
    globalThis.setControlLabels(controlLabels);
    width.onclick = () => {
        // Keep visible text at the same height when changing line lengths.
        const line = scrollY > 0 && document.caretRangeFromPoint?.(innerWidth / 2, Math.min(64, innerHeight / 3));
        const top = line && line.getBoundingClientRect().top;
        root.classList.toggle("lt-wide");
        globalThis.setControlLabels(controlLabels);
        if (line) scrollBy(0, line.getBoundingClientRect().top - top);
        refresh();
    };


    // Delegate hover to the document. No table scan or layout measurements
    // on initial render, and no resize/scroll work when away from a table.
    let hovered, active, frame;
    function position() {
        frame = 0;
        if (!hovered || hovered.scrollWidth <= hovered.clientWidth ||
            !["auto", "scroll"].includes(getComputedStyle(hovered).overflowX)) {
            expand.hidden = true;
            return;
        }
        const rect = hovered.getBoundingClientRect();
        const top = Math.max(6, rect.top + 2);
        expand.hidden = rect.bottom < top + 32 || rect.top >= innerHeight;
        if (!expand.hidden) {
            expand.style.top = top + "px";
            expand.style.left = Math.max(4, rect.left - 22) + "px";
        }
    }
    function refresh() {
        if (hovered && !frame) frame = requestAnimationFrame(position);
    }
    function track(element) {
        if (active || expand.contains(element)) return;
        const table = element?.closest?.("table");
        if (hovered === table) return;
        hovered = table;
        if (frame) cancelAnimationFrame(frame);
        position();
    }
    document.addEventListener("mouseover", event => track(event.target));
    document.addEventListener("mouseout", event => { if (!event.relatedTarget) track(null); });
    document.addEventListener("focusin", event => track(event.target));
    window.addEventListener("scroll", event => { if (event.target !== hovered) refresh(); }, true);
    window.addEventListener("resize", refresh);

    function restore() {
        if (!active) return;
        const {table, spacer, left, x, y} = active;
        active = null;
        sheet.remove();
        root.classList.remove("lt-table-open");
        spacer.replaceWith(table);
        table.scrollLeft = left;
        window.scrollTo(x, y);
        window.webkit.messageHandlers.previewTable.postMessage(false);
    }
    function dismiss() {
        if (document.fullscreenElement === sheet) document.exitFullscreen().catch(restore);
        else restore();
    }
    globalThis.closePreviewTable = dismiss;
    globalThis.resetPreviewTable = () => {
        track(null);
        if (active) restore();
    };
    document.addEventListener("fullscreenchange", () => {
        if (!document.fullscreenElement) restore();
    });
    sheet.addEventListener("keydown", event => {
        if (event.key === "Escape") {
            event.preventDefault();
            dismiss();
        } else if (event.key === "Tab") {
            event.preventDefault();
            (document.activeElement === close ? scroller : close).focus({preventScroll: true});
        }
    });
    close.onclick = dismiss;
    expand.onclick = event => {
        const table = hovered;
        if (!table || table.scrollWidth <= table.clientWidth) return;
        // Move the existing table, keeping its original place and scroll
        // offsets. Only the viewport scrolls, even for very tall tables.
        const spacer = document.createElement("div");
        spacer.style.height = table.getBoundingClientRect().height + "px";
        spacer.style.margin = getComputedStyle(table).margin;
        track(null);
        active = {table, spacer, left: table.scrollLeft, x: scrollX, y: scrollY};
        table.replaceWith(spacer);
        scroller.append(table);
        actions.append(sheet);
        root.classList.add("lt-table-open");
        window.webkit.messageHandlers.previewTable.postMessage(true);
        // The overlay also works when the system blocks element fullscreen.
        if (event.isTrusted && document.fullscreenEnabled) sheet.requestFullscreen().catch(() => {});
        scroller.focus({preventScroll: true});
        scroller.scrollTo(active.left, 0);
    };
})();
