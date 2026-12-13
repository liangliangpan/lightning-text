// A run of backticks inside the selection must be shorter than its delimiters.
function inlineCode(text) {
    if (!text) return text;
    let length = 1;
    for (const run of text.matchAll(/`+/g)) length = Math.max(length, run[0].length + 1);
    const fence = "`".repeat(length);
    const pad = text.startsWith("`") || text.endsWith("`") ||
        (/^ .* $/.test(text) && text.trim()) ? " " : "";
    return fence + pad + text + pad + fence;
}

function contents(text, depth) {
    const entries = [], anchors = new Set();
    let fence = null, base = 6;
    for (const line of text.split("\n")) {
        const block = /^ {0,3}(`{3,}|~{3,})(.*)$/.exec(line);
        if (block) {
            if (!fence) fence = block[1];
            else if (block[1].startsWith(fence) && !block[2].trim()) fence = null;
            continue;
        }
        if (fence) continue;
        const heading = /^ {0,3}(#{1,6})[ \t]+(.+)$/.exec(line);
        if (!heading) continue;
        const level = heading[1].length;
        const label = heading[2].replace(/[ \t]+#+[ \t]*$/, "").trim();
        const slug = label.toLowerCase().replace(/[^\p{L}\p{M}\p{N}_ -]/gu, "").replace(/ /g, "-");
        if (!slug) continue;
        let id = slug, index = 1;
        while (anchors.has(id)) id = slug + "-" + index++;
        anchors.add(id);
        if (level > depth) continue;
        base = Math.min(base, level);
        entries.push({level, id, label: label.replace(/[\\[\]]/g, "\\$&")});
    }
    return entries.map(e => "  ".repeat(e.level - base) + "- [" + e.label + "](#" + e.id + ")\n").join("");
}

LT.register({
    quote(view) {
        view.replaceSelections(text => "> " + text.replace(/\n(?!$)/g, "\n> "));
    },
    unquote(view) {
        for (const s of view.selections) {
            for (const prefix of view.substr(s.start, s.end).matchAll(/^> ?/gm)) {
                const at = s.start + prefix.index;
                view.erase(at, at + prefix[0].length);
            }
        }
    },
    code(view) {
        for (const s of view.selections) {
            if (s.text) view.replace(s.start, s.end, inlineCode(s.text));
        }
    },
    contents(view) {
        const list = contents(view.text, view.settings.depth);
        const s = view.primary;
        if (!list) return;
        const leading = s.start && view.text[s.start - 1] !== "\n" ? "\n" : "";
        if (s.start === s.end) view.insert(s.start, leading + list);
        else view.replace(s.start, s.end, leading + list);
    }
});
