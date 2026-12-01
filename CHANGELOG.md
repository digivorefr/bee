# Changelog

What changed in each version of Bee, newest first. The first version listed is the version the application is built as, and Bee shows this file under Help › What’s new in Bee.

## 1.4.1 — 2026-11-30

### Changed

- Settings are encrypted like the rest: a program that writes in Bee's data folder can no longer turn off certificate checks or the question asked before a secret is revealed, nor let itself in as an agent. Once every file is encrypted, one found in clear afterwards was put there by another program: Bee does not read it, moves it aside and says so.
- While your data is locked, the window says so and offers to unlock it, and nothing can be changed until then: nothing done meanwhile is lost when it opens.
- The username of a Basic authorization is a secret like the password: it stays out of collection files, out of what agents read and out of cURL commands, and is masked wherever it shows.
- A file of this Mac that a request uploads is sent only once you chose it in Bee: one named by an imported or shared collection has to be chosen again in the request's body.
- A redirect to another host, port or scheme no longer takes the authorization, cookies and secret headers along, and one that would send the body there again is not followed.
- Agents: a secret variable stays in the part of the request that sends it, a row turned off or a script naming it no longer counts, and a send no longer follows a redirect elsewhere. What a server hands out as a credential (a cookie, a token) is masked in what they read, and so is a secret written with escapes of any kind (JSON, HTML, percent-encoding twice). The question names the files a request uploads, and takes no answer for a moment once it shows, even after waiting behind another window. Turning a program away stands even if a question it raised at the same time was allowed, and a fork whose merge you are reading is not revised meanwhile.
- An update is unpacked and checked in a folder beside Bee that only you can enter, no longer in a temporary folder.
- A `+` written in a parameter is sent as a space, as Postman, curl and browsers do: a pasted address such as `?q=hello+world` reaches the server as it would from them. Write `%2B` for a plus; one that a variable or a secret brings stays a plus.
- Notices wait their turn: an error stays until you dismiss it and is no longer replaced by a line that passes, every file that could not be read is named, and importing several files says what each one did.
- While Bee opens your data (the Keychain may be asking), the window says so instead of offering what it would refuse. Agents get no answer meanwhile, nor while the data is locked.
- Labels, menus and buttons are written in sentence case (Check for updates…, What’s new in Bee, Merge into original…), and say one thing one way. Copying something says what was copied.
- Variable tables look and behave like the tables of a request: the same row, and the lock shows on a secret row or under the pointer.
- A name only looks like a credential when it is one: `monkey`, `hockey` or `author` no longer make a value secret, `apiKey`, `X-Auth` and `accesskey` still do.
- A request says which version of Bee sends it (`User-Agent: Bee/1.4.1`), and a status without its phrase gets the current one (`413 Content Too Large`).
- Masking secrets in a long response is about four times faster.

### Fixed

- Bee no longer stops responding when it restarts after installing an update. The fix works from this version on: the update that brought it may still have frozen Bee, with the new version already in place once it was forced to quit.
- Unlocking twice in a row could erase your collections, environments and secrets.
- Making plain a secret that only holds `{{placeholders}}` no longer empties it.
- A script that removes a variable no longer removes the ones of the same name you keep turned off.
- A collection whose data could not be decrypted is no longer replaced by its collection file.
- A folder set to send no authorization says so in its collection file, instead of inheriting the collection's for whoever opens the file.
- A collection file that could not be read for a moment (a merge in progress) is written again once it can be.
- A request moved from one collection file to another keeps its forks and its history.
- The fields of a form keep their description and their other files in the collection file.
- Request › Delete chosen in the menu deletes the request, not the text before the cursor.
- A pre-request script that changes the address keeps the parameters as they were: a `#` or a `&` in a value no longer splits it, and a secret row stays secret.
- Cancelling a request stops what its scripts were still sending at once, not when their time runs out.
- A script can no longer make Bee quit by handing a timer a delay that is not a number.
- Reveal shows the response it was asked for, not one that came in while Touch ID was asked.
- A fork's merge can no longer be reviewed while the data is locked, and a refused merge leaves the review open. A question from an agent comes before it, and the review comes back after.
- Bee restarts after installing an update even when a sheet is open.
- A request deleted on one side and moved on the other (a collection file and Bee) stays deleted.
- cURL: an Authorization header wins over `-u`, as in curl; `--json` asks for JSON back; `$'…'` reads as bash reads it. A query API key is written once in a copied command.
- An import says “1 request”, not “1 requests”.
- A collection set to send no authorization no longer says it overrides a parent it does not have.
- Agents: a change proposed on a fork could set the header or the parameter of an API key that a folder of its original sends.

## 1.4.0 — 2026-11-30

### Changed

- Everything Bee keeps on this Mac is encrypted now, not only secrets: the values of variables, requests, drafts, forks and history are sealed with the key of the vault, which the Keychain gives Bee alone. A program that reads Bee's data folder, an AI agent included, finds nothing it can use; one that asks the Keychain for the key makes macOS ask you first. Files written by an earlier version are encrypted the first time Bee reads them.
- A plain variable named like a credential (token, secret, password, API key…) that holds a value of its own becomes a secret, once, and Bee lists the ones it changed.
- Bee runs with the hardened runtime: no code can be injected into it at launch to use its key.

## 1.3.0 — 2026-11-26

### Added

- Collections and environments can be sorted by name, A to Z or Z to A, from the menu beside the + of their heading, which then reads A–Z or Z–A. A collection or an environment added or renamed takes its place by name.
- Drag a collection or an environment onto another to move it there: a line of honey shows where it would land, and the others move aside once it is dropped. Move Up and Move Down in its menu do the same. A list sorted by name then keeps the order you give it from what you see; the order you arrange is kept when you sort by name and comes back with Manual.
- Requests and folders are ordered in their collection the same way: dragged, one lands before or after the row under the pointer (by its upper or lower half), or into a folder dropped in its middle; Move Up and Move Down in its menu move it among what holds it. Collection files keep that order.
- What a collection holds can be sorted by name too, folders first, from the menu that comes up on its row under the pointer (or Sort Requests in its menu); the row then reads A–Z or Z–A. Sorting changes what Bee shows, not the collection file; moving one of its requests by hand gives the collection the order shown.

## 1.2.0 — 2026-11-18

### Added

- Forks: try changes on a request of a collection without touching it (Request › Fork). A fork is kept on this Mac only and has a page of its own colour. The parts it has not changed follow the original.
- A fork is merged into its original part by part, with a choice where both changed; it can also be kept as a new request, or discarded. A request can have as many forks as needed.

- Each collection has a file in `~/Documents/Bee`, in Postman's Collection v2.1 format, kept up to date as the collection changes. Send the file as it is; drop one in the folder and its collection appears; edit it elsewhere and Bee takes the change in, says so, and keeps what you changed in Bee meanwhile. Settings › Collections chooses another folder.
- A collection file never holds a secret nor the value of a variable: it holds the names of the variables, and marks where a secret goes. What Bee does not model in a file written by Postman (saved responses, other kinds of authorization, descriptions) is kept as it was.

- AI agents can use Bee through the MCP relay shipped in the application (Settings › Agents, off by default). You choose what they may do (read, send, propose) and in which collections. An agent never gets a secret value; Bee asks you before a program connects for the first time and before each request it sends, and asks again when that request has changed; a change it proposes arrives as a fork for you to merge or discard, which it can send and revise to see what the change returns: Bee then shows you all the fork changes before you agree. A proposal cannot change where a request is sent, nor point it at a secret it does not use already. An agent can send with an environment it names instead of the active one, without ever reading what it holds and without changing the one you work with: the question says which one it is. When you agree, an agent also reads the last response you got for a request without sending it again, and reads a long body piece by piece.

### Fixed

- A GET request sent with a body now says why macOS refuses to send it.
- A secret a server sends back is masked in a response whose text is not UTF-8 too.

## 1.1.0 — 2026-11-18

### Added

- Bee asks GitHub once a day whether a newer version is published, and says so when there is one. Bee › Check for Updates… asks at once; Settings › Updates turns the daily question off.
- A release signed by the publisher is installed by Bee itself: it downloads the new version, checks its signature, takes its place and restarts.

### Fixed

- A body or script editor no longer jumps between two heights when scroll bars are always shown, as they are with a mouse connected.

## 1.0.0 — 2026-11-16

First public release.

### Requests

- A request reads as one document in wire order: path variables, parameters, authorization, headers, body, scripts, settings. Its response is the facing page.
- Bodies: JSON and other raw text, URL-encoded and multipart forms, a file, GraphQL.
- Authorization by bearer token, basic credentials or API key, set on a request or inherited from its folder or collection.
- Paste a cURL command in the URL field to fill a request; copy any request as cURL.
- Collections and folders, one-off requests kept outside any collection, and a history of what was sent.

### Variables

- `{{name}}` is replaced by the variable of that name: the active environment first, then the collection, then the globals.
- A path segment written `:name` is a path variable. Its value is set on the request and may use variables; left empty, it takes the variable of the same name.
- Built-in values: `{{$uuid}}`, `{{$timestamp}}`, `{{$isoTimestamp}}`, `{{$randomInt}}`.

### Scripts

- Pre-request and post-response scripts in JavaScript, on a request, a folder or a collection.
- The `bee` object (alias `pm` for Postman scripts) reads and writes variables, rewrites the request, reads the response, records tests and sends other requests.

### Secrets

- Secret values are kept in an encrypted vault whose key is in the login Keychain; no file, export, history entry or cURL command holds one.
- A secret is masked wherever it is shown; revealing or copying it asks for Touch ID or the account password.

### Import and export

- Import Postman collections (v2.0 and v2.1) and environments.
- Export a collection or an environment as a Bee archive, without its secret values.
