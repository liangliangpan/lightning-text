# Postman · HTTP and JSON client

This is LightningText's built-in API v2 tool for testing HTTP services.
Its code and interface are local to LightningText. No Postman account,
cloud service or external library is required.

Open **… ▸ Postman** on the tab bar. Use **Settings ▸ Plug-ins** to pin
the icon or revoke network access. No request runs on startup, import or
selection. The first send opens the network permission panel.

## Repeat a test

1. Use the environment control next to **Save** to create a profile
   called Local. Set `baseUrl` to the URL of your development server.
2. Enter `{{baseUrl}}/orders`, select POST and set the body to JSON.
   Use **Params** for repeated query keys, **Headers** for custom fields
   and **Auth** for Bearer, Basic or an API key in a header or query.
3. Under **Tests**, add a status check and a JSON field such as
   `$.items[0].id`. The path syntax supports dotted names and numeric
   array indexes. JSON equality compares the displayed scalar text.
4. Click **Save**, enter a collection and a request name, then press
   **⌘Return**. Press **Esc** to cancel. Review status, elapsed time,
   UTF-8 response body size, raw text, headers and test results.
5. Select the saved request to repeat it. A selected environment takes
   precedence over the one saved with the request. Change profiles to
   test another server. Review the target before sending credentials.

## Local data

The tool saves named requests and environments to
`~/.lightning-text/plugins/.postman.json` on explicit save. The file
has mode 0600 and a 4 MiB limit. **Remember** stores a direct auth value
or private variable in plaintext in that file. Programs running as your
user and backups may also read it. Uncheck **Remember** and save again
to remove that value from the file. Saving only the reference
`{{token}}` lets a request use a different value in each environment.

Ordinary variables, URLs, request bodies, tests and unrecognized custom
fields are saved as entered. Put sensitive data in **Auth** or use a
private variable. The client omits literal values for common sensitive
header and parameter names, including Authorization, Cookie and API keys.
Review all content before copying it. A server can echo a secret in its
response. Responses are never added to the library.

The active draft, session-only variables and up to 30 recent HTTP
responses' request definitions (under 64 KiB each) survive WebView eviction
in memory. Closing the tab discards them. A backgrounded page cancels
outstanding requests. The client has no persistent cookie jar, follows
no redirects and uses the network limits in the [SDK guide](../README.md).

## Interchange

Paste a simple cURL command in the address field or use **Import**.
The parser supports a single URL, method, headers, Basic auth and one
inline body. It never runs shell commands or reads files. Unsupported
options produce an error. **Generate cURL** replaces sensitive values
with placeholders.

Paste Postman v2 collection JSON to import HTTP requests. Nested folders
become collection names. Raw and URL-encoded bodies and supported auth
types transfer. Export copies a v2.1 collection as JSON. Environments,
scripts, examples, inline auth secrets and LightningText tests are
excluded. There is no script execution or collection runner.

Run `--postmantest` on the packaged app for an isolated loopback test.
