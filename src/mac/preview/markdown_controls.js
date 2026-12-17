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
            display: grid; grid-template: 48px minmax(0, 1fr) auto / minmax(0, 1fr);
            height: 100%; margin: 0; box-sizing: border-box; overflow: hidden;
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
            min-height: 0; min-width: 0; overflow: auto; overscroll-behavior: contain;
            outline: none;
        }
        .markdown-body .lt-inline-scroll {
            width: fit-content; max-width: 100%; overflow: auto; margin-bottom: var(--base-size-16);
        }
        .markdown-body .lt-inline-scroll > table,
        .markdown-body .lt-table-scroll > table {
            /* Embedded HTML tables may bring their own inline scroll rules. */
            display: table !important; max-width: none !important; overflow: visible !important;
            width: 100%; margin: 0;
        }
        .markdown-body .lt-table-scroll > table > thead > tr > th {
            position: sticky; top: 0; z-index: 1; background: var(--bgColor-muted);
            box-shadow: inset 0 -1px var(--borderColor-default);
        }
        :where(.markdown-body) th:has(> .lt-column-grip) { position: relative; }
        .markdown-body .lt-sized > table {
            width: var(--lt-table-width) !important; table-layout: fixed; overflow-wrap: anywhere;
        }
        .lt-column-grip {
            position: absolute; inset-block: 0; inset-inline-end: -1px; width: 11px; z-index: 1;
            cursor: col-resize; touch-action: none; -webkit-user-select: none;
        }
        .lt-column-grip::after {
            content: ""; position: absolute; inset-block: 25%; inset-inline-end: 2px;
            width: 2px; border-radius: 2px;
        }
        /* Center the hit area on interior rules. Keep the outermost
           grip inside the table to avoid creating a scrollbar on hover. */
        th:not(:last-child) > .lt-column-grip { inset-inline-end: -6px; }
        th:not(:last-child) > .lt-column-grip::after { inset-inline-end: 5px; }
        th:hover > .lt-column-grip::after { background: var(--borderColor-default); }
        .lt-column-grip:is(:hover, :focus-visible, .lt-dragging)::after {
            inset-block: 0; background: var(--fgColor-accent);
        }
        .markdown-body.lt-resizing { cursor: col-resize; -webkit-user-select: none; }
        .lt-table-rail {
            max-width: 100%; height: 14px; overflow-x: scroll;
            overflow-y: hidden; overscroll-behavior: contain;
        }
        .lt-table-rail > div { height: 1px; }
        .lt-table-scroll::-webkit-scrollbar { width: 14px; height: 0; background: var(--bgColor-muted); }
        .lt-table-rail::-webkit-scrollbar { height: 14px; background: var(--bgColor-muted); }
        .lt-table-scroll::-webkit-scrollbar-thumb, .lt-table-rail::-webkit-scrollbar-thumb {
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
    let hovered, active, frame, drag;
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
    // A native scrollbar in its own bottom row. The main viewport still
    // handles horizontal trackpad gestures, keyboard and selection scrolling.
    const rail = document.createElement("div");
    rail.className = "lt-table-rail";
    rail.hidden = true;
    const trackWidth = rail.appendChild(document.createElement("div"));
    sheet.append(bar, scroller, rail);
    function sizeRail() {
        const width = scroller.clientWidth, content = scroller.scrollWidth;
        rail.hidden = content <= width;
        if (rail.hidden) return;
        rail.style.width = width + "px";
        trackWidth.style.width = content + "px";
        rail.scrollLeft = scroller.scrollLeft;
    }
    const sizes = new ResizeObserver(sizeRail);
    scroller.onscroll = () => {
        if (!rail.hidden && rail.scrollLeft !== scroller.scrollLeft) rail.scrollLeft = scroller.scrollLeft;
    };
    rail.onscroll = () => {
        if (!rail.hidden && scroller.scrollLeft !== rail.scrollLeft) scroller.scrollLeft = rail.scrollLeft;
    };
    globalThis.setControlLabels = labels => {
        const wide = root.classList.contains("lt-wide");
        label(width, labels[wide ? 1 : 0], wide);
        label(expand, labels[2], false);
        label(close, labels[3], true);
        caption.textContent = labels[4];
        sheet.setAttribute("aria-label", labels[4]);
        controlLabels = labels;
        for (const grip of (active ?? hovered)?.grips ?? []) grip.title = labels[5];
    };
    globalThis.setControlLabels(controlLabels);
    width.onclick = () => {
        // Keep visible text at the same height when changing line lengths.
        const line = scrollY > 0 && document.caretRangeFromPoint?.(innerWidth / 2, Math.min(64, innerHeight / 3));
        const top = line && line.getBoundingClientRect().top;
        root.classList.toggle("lt-wide");
        globalThis.setControlLabels(controlLabels);
        if (line) scrollBy(0, line.getBoundingClientRect().top - top);
        // An explicit width change can remove overflow immediately. WebKit
        // suspends animation frames when the window is completely covered.
        if (hovered) {
            if (frame) cancelAnimationFrame(frame);
            position();
        }
    };

    // In WebKit even a small horizontal delta can latch a whole gesture to
    // a wide table. Handle both axes from the first event so changing from
    // sideways to vertical still scrolls the page. Only the hovered, purely
    // horizontal viewport needs a non-passive listener.
    let wheelBox;
    function scrollTable(event) {
        if (!event.cancelable || event.defaultPrevented || event.ctrlKey || event.metaKey || event.shiftKey ||
            event.deltaMode !== WheelEvent.DOM_DELTA_PIXEL) return;
        const {deltaX, deltaY} = event;
        if (!deltaX && !deltaY) return;
        event.preventDefault();
        if (Math.abs(deltaY) >= Math.abs(deltaX)) window.scrollBy(0, deltaY);
        else event.currentTarget.scrollBy(deltaX, 0);
    }
    function watchWheel(box) {
        if (box === wheelBox) return;
        wheelBox?.removeEventListener("wheel", scrollTable);
        wheelBox = box;
        wheelBox?.addEventListener("wheel", scrollTable, {passive: false});
    }

    // Delegate hover to the document. No table scan or layout measurements
    // on initial render, and no resize/scroll work when away from a table.
    function position() {
        frame = 0;
        const box = hovered?.box ?? hovered?.table;
        if (!box || box.scrollWidth <= box.clientWidth ||
            !["auto", "scroll"].includes(getComputedStyle(box).overflowX)) {
            watchWheel(null);
            expand.hidden = true;
            return;
        }
        watchWheel(box.scrollHeight <= box.clientHeight ? box : null);
        const rect = box.getBoundingClientRect();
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
    // The ordinary Markdown table doubles as its own scrolling block.
    // Only a resized table needs a separate viewport and a fixed colgroup.
    const inlineLayouts = new WeakMap();
    function track(element) {
        if (active || drag || expand.contains(element) || (element && element === hovered?.box)) return;
        const table = element?.closest?.("table") ?? null;
        if ((hovered?.table ?? null) === table) return;
        if (hovered?.grips) {
            for (const grip of hovered.grips) grip.remove();
            hovered.grips = hovered.cells = null;
        }
        hovered = table ? inlineLayouts.get(table) ?? {table} : null;
        if (hovered) attachGrips(hovered);
        if (frame) cancelAnimationFrame(frame);
        position();
    }
    document.addEventListener("mouseover", event => track(event.target));
    document.addEventListener("mouseout", event => { if (!event.relatedTarget) track(null); });
    document.addEventListener("focusin", event => track(event.target));
    // On a quick return from outside the table, WebKit can hit-test the
    // header just before the mouseover handler installs the separators.
    document.addEventListener("pointerdown", event => {
        if (active || drag || event.button !== 0 || !event.target.closest?.("th")) return;
        track(event.target);
        if (!hovered?.grips || hovered.grips.includes(event.target)) return;
        const hit = document.elementFromPoint(event.clientX, event.clientY);
        if (hovered.grips.includes(hit)) hit.onpointerdown(event);
    });
    window.addEventListener("scroll", event => { if (event.target !== hovered?.table && event.target !== hovered?.box) refresh(); }, true);
    window.addEventListener("resize", refresh);

    // Inline and full-screen views can have very different natural widths.
    // Keep them independent and let a live render discard both with the table.
    const sheetWidths = new WeakMap();
    function insertGroup(view) {
        const {table, group} = view;
        table.insertBefore(group, table.caption?.nextSibling ?? table.firstChild);
    }
    function fixColumns(view) {
        const {table, cells} = view;
        if (!view.saved) {
            const initial = cells.map(cell => cell.getBoundingClientRect().width);
            // In block layout the visible table width omits off-screen columns.
            const total = Math.max(table.scrollWidth, table.getBoundingClientRect().width);
            view.saved = {initial, current: initial.slice(), total};
        }
        const {current, total} = view.saved;
        const group = view.group = document.createElement("colgroup");
        for (const width of current) {
            group.appendChild(document.createElement("col")).style.width = width + "px";
        }
        const left = table.scrollLeft;
        if (view === active) {
            sheetWidths.set(table, view.saved);
        } else {
            const box = view.box = document.createElement("div");
            box.className = "lt-inline-scroll";
            table.replaceWith(box);
            box.append(table);
            inlineLayouts.set(table, view);
        }
        insertGroup(view);
        view.box.classList.add("lt-sized");
        view.box.style.setProperty("--lt-table-width", total + "px");
        if (view !== active) view.box.scrollLeft = left;
    }
    function resizeColumn(view, index, width) {
        if (!view.group) fixColumns(view);
        const {saved, box} = view;
        const minimum = Math.min(64, saved.initial[index]);
        const next = Math.max(minimum, width ?? saved.initial[index]);
        if (next === saved.current[index]) return;
        saved.total += next - saved.current[index];
        saved.current[index] = next;
        view.group.children[index].style.width = next + "px";
        box.style.setProperty("--lt-table-width", saved.total + "px");
        view.grips[index].setAttribute("aria-valuenow", Math.round(next));
        if (view !== active) refresh();
    }
    function finishResize(view) {
        if (view === active || !view.group) return;
        const {table, box, saved} = view;
        if (saved.current.every((value, i) => value === saved.initial[i])) {
            // Return to responsive automatic layout after the last reset.
            const left = box.scrollLeft;
            view.group.remove();
            box.replaceWith(table);
            table.scrollLeft = left;
            inlineLayouts.delete(table);
            view.box = view.group = view.saved = null;
        }
        if (frame) cancelAnimationFrame(frame);
        position();
    }
    function endDrag() {
        if (!drag) return;
        const {view, grip, frame, events} = drag;
        cancelAnimationFrame(frame);
        events.abort();
        grip.classList.remove("lt-dragging");
        document.body.classList.remove("lt-resizing");
        drag = null;
        finishResize(view);
    }
    function attachGrips(view) {
        const {table} = view;
        const row = table.tHead?.rows[0];
        if (!row || table.tHead.rows.length !== 1 ||
            (!view.group && table.querySelector(":scope > colgroup"))) return;
        const cells = Array.from(row.cells);
        // GFM has one header per column. Preserve complex embedded HTML.
        if (cells.some(cell => cell.localName !== "th" || cell.colSpan !== 1 || cell.rowSpan !== 1)) return;
        view.cells = cells;
        const direction = getComputedStyle(table).direction === "rtl" ? -1 : 1;
        view.grips = cells.map((cell, index) => {
            const grip = document.createElement("span");
            grip.className = "lt-column-grip";
            grip.title = controlLabels[5];
            grip.tabIndex = 0;
            grip.setAttribute("role", "separator");
            grip.setAttribute("aria-orientation", "vertical");
            grip.setAttribute("aria-label", cell.textContent || String(index + 1));
            grip.onfocus = () => grip.setAttribute("aria-valuenow", Math.round(cell.getBoundingClientRect().width));
            grip.onpointerdown = event => {
                if (event.button !== 0 || drag) return;
                event.preventDefault();
                // The first inline resize reparents the table. Capture on a
                // stable ancestor so WebKit keeps delivering this gesture.
                const id = event.pointerId, start = event.clientX;
                const width = cell.getBoundingClientRect().width;
                const events = new AbortController();
                const options = {signal: events.signal};
                if (event.isTrusted) (view.group ? grip : document.body).setPointerCapture(id);
                drag = {view, grip, events};
                grip.classList.add("lt-dragging");
                document.body.classList.add("lt-resizing");
                let x;
                function apply() {
                    drag.frame = 0;
                    resizeColumn(view, index, width + direction * (x - start));
                }
                document.addEventListener("pointermove", e => {
                    if (e.pointerId !== id || (x === undefined && e.clientX === start)) return;
                    const first = x === undefined;
                    x = e.clientX;
                    if (first) apply();
                    else if (!drag.frame) drag.frame = requestAnimationFrame(apply);
                }, options);
                document.addEventListener("pointerup", e => {
                    if (e.pointerId !== id) return;
                    cancelAnimationFrame(drag.frame);
                    if (x !== undefined || e.clientX !== start) {
                        x = e.clientX;
                        apply();
                    }
                    endDrag();
                }, options);
                document.addEventListener("pointercancel", e => {
                    if (e.pointerId !== id) return;
                    if (view.group) resizeColumn(view, index, width);
                    endDrag();
                }, options);
                document.addEventListener("lostpointercapture", e => {
                    if (e.pointerId === id) endDrag();
                }, options);
            };
            grip.ondblclick = () => {
                if (!view.group) return;
                resizeColumn(view, index);
                finishResize(view);
            };
            grip.onkeydown = event => {
                if (event.key !== "ArrowRight" && event.key !== "ArrowLeft") return;
                event.preventDefault();
                const step = (event.key === "ArrowRight" ? 1 : -1) * (event.shiftKey ? 1 : 8);
                resizeColumn(view, index, cell.getBoundingClientRect().width + direction * step);
                finishResize(view);
            };
            return cell.appendChild(grip);
        });
        if (view.saved && !view.group) fixColumns(view);
    }
    window.addEventListener("blur", endDrag);
    function restore() {
        if (!active) return;
        const {table, spacer, left, x, y, origin} = active;
        endDrag();
        sizes.disconnect();
        for (const grip of active.grips ?? []) grip.remove();
        if (active.group) {
            active.group.remove();
            scroller.classList.remove("lt-sized");
            scroller.style.removeProperty("--lt-table-width");
        }
        active = null;
        rail.hidden = true;
        sheet.remove();
        root.classList.remove("lt-table-open");
        if (origin) {
            insertGroup(origin);
            origin.box.append(table);
        }
        const box = origin?.box ?? table;
        spacer.replaceWith(box);
        box.scrollLeft = left;
        window.scrollTo(x, y);
        window.webkit.messageHandlers.previewTable.postMessage(false);
    }
    function dismiss() {
        if (document.fullscreenElement === sheet) document.exitFullscreen().catch(restore);
        else restore();
    }
    globalThis.closePreviewTable = dismiss;
    globalThis.resetPreviewTable = () => {
        endDrag();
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
            const last = active.grips?.at(-1) ?? scroller;
            if (document.activeElement === (event.shiftKey ? close : last)) {
                event.preventDefault();
                (event.shiftKey ? last : close).focus();
            }
        }
    });
    close.onclick = dismiss;
    expand.onclick = event => {
        if (!hovered || drag) return;
        const {table} = hovered;
        const origin = inlineLayouts.get(table);
        const box = origin?.box ?? table;
        if (box.scrollWidth <= box.clientWidth) return;
        // Move the existing table, keeping its original place and scroll
        // offsets. Only the viewport scrolls, even for very tall tables.
        const spacer = document.createElement("div");
        spacer.style.height = box.getBoundingClientRect().height + "px";
        spacer.style.margin = getComputedStyle(box).margin;
        track(null);
        active = {table, spacer, origin, box: scroller, saved: sheetWidths.get(table),
                  left: box.scrollLeft, x: scrollX, y: scrollY};
        box.replaceWith(spacer);
        origin?.group.remove();
        scroller.append(table);
        actions.append(sheet);
        root.classList.add("lt-table-open");
        window.webkit.messageHandlers.previewTable.postMessage(true);
        // The overlay also works when the system blocks element fullscreen.
        if (event.isTrusted && document.fullscreenEnabled) sheet.requestFullscreen().catch(() => {});
        attachGrips(active);
        scroller.focus({preventScroll: true});
        scroller.scrollTo(active.left, 0);
        sizes.observe(scroller);
        sizes.observe(table);
        sizeRail();
    };
})();
