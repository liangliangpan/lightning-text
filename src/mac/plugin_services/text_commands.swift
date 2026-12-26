import Foundation
import JavaScriptCore

// One sandboxed process and a fresh JS VM per explicit invocation. No native
// objects, Data, file paths, callbacks or persistent globals cross into JS.
signal(SIGALRM, SIG_DFL)
alarm(3)
let input = FileHandle.standardInput.readDataToEndOfFile()
guard input.count <= 10 * 1024 * 1024, let json = String(data: input, encoding: .utf8),
      let context = JSContext() else { exit(1) }
let run = context.evaluateScript(#"""
(function (input) {
    "use strict";
    const {source, id, view} = JSON.parse(input);
    const stringify = JSON.stringify;
    const edits = [];
    let units = 0;
    function replace(start, end, text) {
        if (!Number.isSafeInteger(start) || !Number.isSafeInteger(end) ||
            start < 0 || start > end || end > view.size || typeof text !== "string")
            throw Error("Invalid edit");
        units += text.length;
        if (edits.length >= 1024 || units > 2097152) throw Error("Edit limit");
        edits.push({start, end, text});
    }
    if (view.text !== null)
        for (const s of view.selections) s.text = view.text.slice(s.start, s.end);
    view.primary = view.selections[view.primaryIndex];
    view.substr = (a, b) => {
        if (!Number.isSafeInteger(a) || !Number.isSafeInteger(b) || a < 0 || b < a || b > view.size)
            throw Error("Invalid range");
        if (view.text !== null) return view.text.slice(a, b);
        const s = view.selections.find(s => s.start <= a && b <= s.end);
        if (!s) throw Error("Outside selection");
        return s.text.slice(a - s.start, b - s.start);
    };
    view.replace = replace;
    view.insert = (at, text) => replace(at, at, text);
    view.erase = (a, b) => replace(a, b, "");
    view.replaceSelections = fn => view.selections.forEach((s, i) => replace(s.start, s.end, fn(s.text, i)));
    if (view.scope) {
        for (const s of view.selections) {
            s.isEmpty = s.start === s.end;
            s.anchorPosition = s.anchor === s.start ? s.startPosition : s.endPosition;
            s.headPosition = s.head === s.start ? s.startPosition : s.endPosition;
        }
        view.replaceSelection = (index, text) => {
            if (!Number.isSafeInteger(index) || index < 0 || index >= view.selections.length)
                throw Error("Invalid selection");
            const s = view.selections[index];
            replace(s.start, s.end, text);
        };
        const {text, size} = view;
        view.setText = value => {
            if (text === null) throw Error("Document scope required");
            if (value !== text) replace(0, size, value);
        };
    }
    let command, webLink;
    const LT = Object.freeze({
        register(commands) {
            if (command || !Object.prototype.hasOwnProperty.call(commands, id) ||
                typeof commands[id] !== "function") throw Error("Invalid command");
            command = commands[id];
        },
        openWebLink(url) {
            if (webLink !== undefined || typeof url !== "string" || !url || url.length > 8192)
                throw Error("Invalid web link");
            webLink = url;
        }
    });
    new Function("LT", '"use strict";\n' + source)(LT);
    const result = command(view);
    if (result !== undefined) throw Error("Commands must be synchronous and return nothing");
    return stringify({edits, webLink});
})
"""#)
guard let result = run?.call(withArguments: [json]), context.exception == nil,
      result.isString, let output = result.toString(), output.utf8.count <= 10 * 1024 * 1024 else { exit(1) }
FileHandle.standardOutput.write(Data(output.utf8))
