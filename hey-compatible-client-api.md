# Building a minimal HEY client: sign-in, Imbox, read, open, mark seen, search

This document describes the HTTP API a small third-party client needs in order to:

1. sign in,
2. list the Imbox and tell unseen threads from seen ones,
3. read a thread's messages,
4. open a thread's page in a browser,
5. mark a thread as seen,
6. search the Imbox.

In HEY, reading a thread and marking it seen are separate actions. The read endpoints
below return content and leave the seen state alone. Marking a thread seen is its own
`POST` request, which the client sends when it decides to.

Everything here comes from the source of hey-cli (`internal/auth`, `internal/mail`,
`internal/tui/mail.go`) and the HEY SDK it uses (`github.com/basecamp/hey-sdk/go` v0.37.0,
`internal/mcpserver/model/openapi.json` in hey-cli). It was not checked against
HEY's server code.

## Base URL and common headers

- Base URL: `https://app.hey.com`.
- Every API request carries:
  - `Authorization: Bearer ACCESS_TOKEN`
  - `Accept: application/json`
  - `User-Agent`: your client's own name and version. hey-cli sends
    `HEY-CLI/VERSION (OS ARCH; https://github.com/basecamp/hey-cli)`.
- Request bodies are JSON (`Content-Type: application/json`), except at the OAuth token
  endpoint, which takes `application/x-www-form-urlencoded`.
- Timestamps are ISO 8601 in UTC.
- The SDK retries `429` and `503` with exponential backoff (base delay 1 s), up to 3
  attempts for reads and 2 for the mark-seen request.

## 1. Sign-in: OAuth 2.0 authorization code with PKCE

HEY runs its own OAuth server on the same origin. hey-cli is a public client. It has a
client ID and no client secret, and PKCE (S256) takes the secret's place.

| Item | Value |
| --- | --- |
| Client ID | `khMWSVDVSq78oyKA3KtxmYRv` (hey-cli's, `internal/auth/auth.go`) |
| Client secret | none |
| Authorization endpoint | `https://app.hey.com/oauth/authorizations/new` |
| Token endpoint | `https://app.hey.com/oauth/tokens` |
| Redirect URI | `http://127.0.0.1:PORT/callback`, on any free loopback port (RFC 8252 §7.3) |
| Scope | none: hey-cli sends no `scope` parameter |
| PKCE | `code_challenge_method=S256` |

### install_id

hey-cli also sends an `install_id` on the authorization request, the code exchange, and
every refresh. It is a random version-4 UUID (lowercase, for example
`3f2b8c1e-9a4d-4e7b-8c21-5d6f7a8b9c0d`), generated once per installation and kept across
sign-outs. HEY uses it to identify the device and alerts the account holder about a
sign-in from a device it has not seen. The mobile apps send the same shape.

### Step 1: start a loopback listener

Listen on `127.0.0.1:0` and read the port the OS assigned. The redirect URI is
`http://127.0.0.1:PORT/callback`. Start listening before building the authorization URL,
because that URL has to contain the port.

### Step 2: open the authorization URL in the browser

Generate:

- `code_verifier`: 32 random bytes, base64url without padding.
- `code_challenge`: `base64url_nopad(SHA-256(code_verifier))`.
- `state`: 16 random bytes, base64url without padding.

Then open:

```text
https://app.hey.com/oauth/authorizations/new
  ?client_id=khMWSVDVSq78oyKA3KtxmYRv
  &grant_type=authorization_code
  &redirect_uri=http%3A%2F%2F127.0.0.1%3A53682%2Fcallback
  &state=STATE
  &code_challenge=CODE_CHALLENGE
  &code_challenge_method=S256
  &install_id=INSTALL_ID
```

The user signs in to HEY and approves the client.

### Step 3: receive the callback

HEY redirects the browser to `http://127.0.0.1:PORT/callback` with these query
parameters:

- `code` and `state` on success. Reject the callback if `state` differs from the value
  you sent.
- `error` (for example `access_denied`) when the user declines or the request fails.

Show the browser a short "you can close this tab" page, then close the listener.

### Step 4: exchange the code for tokens

```http
POST /oauth/tokens HTTP/1.1
Host: app.hey.com
Content-Type: application/x-www-form-urlencoded

grant_type=authorization_code
&client_id=khMWSVDVSq78oyKA3KtxmYRv
&code=AUTHORIZATION_CODE
&redirect_uri=http%3A%2F%2F127.0.0.1%3A53682%2Fcallback
&code_verifier=CODE_VERIFIER
&install_id=INSTALL_ID
```

A `200` response is a JSON object with `access_token`, `refresh_token`, `token_type`,
`expires_in` (seconds) and `scope`. `scope` may be absent. Compute the expiry as `now + expires_in` and store both tokens.

### Step 5: refresh

hey-cli refreshes once the access token is within 5 minutes of expiring:

```http
POST /oauth/tokens HTTP/1.1
Host: app.hey.com
Content-Type: application/x-www-form-urlencoded

grant_type=refresh_token
&client_id=khMWSVDVSq78oyKA3KtxmYRv
&refresh_token=REFRESH_TOKEN
&install_id=INSTALL_ID
```

The answer has the same shape as in step 4. Store the new refresh token if one comes
back.

How to read a failure (from hey-cli's `oauth.go`):

- `4xx` with `{"error": "invalid_grant"}`: the grant is dead (expired, revoked or
  already used). Delete the stored credentials and sign in again.
- `429`: the token endpoint is rate-limited over a one-hour window. Wait for
  `Retry-After`, or 15 minutes if it is missing.
- Anything else: a transient failure. Keep the credentials and try again later.

### Checking the sign-in

`GET /identity.json` answers the signed-in user's profile. A `401` means the token is not
accepted.

## 2. List the Imbox

```http
GET /imbox.json HTTP/1.1
Host: app.hey.com
Authorization: Bearer ACCESS_TOKEN
Accept: application/json
```

The response is a box (`BoxShowResponse`). Some responses nest these fields under a
`box` key. The SDK flattens that before decoding, so accept both shapes.

```json
{
  "id": 3,
  "kind": "imbox",
  "name": "Imbox",
  "app_url": "https://app.hey.com/imbox",
  "next_history_url": "https://app.hey.com/imbox?page=CURSOR",
  "postings": [
    {
      "id": 4471829,
      "kind": "topic",
      "name": "Kitchen remodel quote",
      "summary": "Hi Jane, attached is the revised quote for the cabinets…",
      "seen": false,
      "bundled": false,
      "muted": false,
      "bubbled_up": false,
      "created_at": "2026-11-24T09:12:03Z",
      "updated_at": "2026-11-24T09:12:03Z",
      "active_at": "2026-11-24T09:12:03Z",
      "observed_at": null,
      "creator": { "id": 88, "name": "Marcus Brody", "email_address": "marcus.brody@example.com" },
      "app_url": "https://app.hey.com/topics/501",
      "app_bundle_url": null
    }
  ]
}
```

A posting is a thread's row in a box. The fields this client needs:

| Field | Meaning |
| --- | --- |
| `id` | The posting ID. The mark-seen request takes this ID, not the topic ID. |
| `kind` | `topic`, `bundle` or `entry`. |
| `seen` | `false` means unseen (unread), `true` means seen. |
| `name` | The thread's subject. When it is empty, fall back to `summary`. |
| `summary` | An excerpt of the latest message. |
| `creator` | The sender, as a `Contact` (`name`, `email_address`, `avatar_url`, …). |
| `app_url` | The thread's web page, `https://app.hey.com/topics/TOPIC_ID` for a plain thread. |
| `app_bundle_url` | For a bundle, a topic URL when the bundle holds exactly one unseen thread. |
| `bubbled_up` | The thread was bubbled up. hey-cli's TUI does not mark it seen on opening. |

### Getting the topic ID

The posting JSON carries no `topic_id`. The only place it names the thread is the URL.
Take the number after `/topics/` in `app_url`. For a `bundle` posting, `app_url` is the
sender's contact page, so use `app_bundle_url` instead. If neither URL contains
`/topics/`, the row does not open a single thread. That happens with a bundle holding
several unseen threads, or none.

### Order and paging

The Imbox lists unseen threads first and seen threads after them. For the next page, take
the `page` query parameter out of `next_history_url` and send it as
`GET /imbox.json?page=CURSOR`. Do not fetch the URL itself. Treat the cursor as opaque. An
empty `postings` list ends the listing.

`GET /imbox/seen.json` returns the Imbox's "Previously Seen" threads alone, ordered by
when they were seen (`observed_at`, newest first). Its `next_history_url` names `/imbox`,
but its cursor belongs to the seen route. Send it back to `/imbox/seen.json?page=CURSOR`,
never to `/imbox.json`.

## 3. Read a thread's messages

Reading a thread takes two kinds of request. The thread and its entry list come first,
and then each message body is a separate request.

### The thread and its entries

```http
GET /topics/501 HTTP/1.1
Host: app.hey.com
Authorization: Bearer ACCESS_TOKEN
Accept: application/json
```

The response is a `Topic`:

| Field | Meaning |
| --- | --- |
| `id`, `name` | The topic ID and subject. |
| `app_url` | The thread's web page. |
| `creator`, `contacts` | The participants. |
| `entries` | The first page of entries, newest first, as summaries without bodies. |
| `latest_entry` | The newest entry. |
| `screened_in` | `false` while the thread is waiting in the Screener. |

For the remaining entries, call `GET /topics/501/entries`, which returns a JSON array of
`Entry`. This list uses geared_pagination: the next page's cursor is in the `Link`
response header (`rel="next"`). Pass it back as `?page=CURSOR`. A page number is not a
valid cursor and keeps returning the first page.

An `Entry` has `id`, `kind` (`message` for an email, and `comment` or
`access_notice` for HEY-internal notes), `subject`, `summary`, `creator`, `created_at`
and `app_url`.

### A message body

```http
GET /messages/ENTRY_ID HTTP/1.1
Host: app.hey.com
Authorization: Bearer ACCESS_TOKEN
Accept: application/json
```

The response is a `Message`:

| Field | Meaning |
| --- | --- |
| `id`, `subject` | The message. |
| `content` | The body, as HTML. |
| `creator` | The author. |
| `sender` | The sending address, when you sent from an alias or another address. |
| `addressed` | The To, Cc and Bcc recipients. |
| `created_at` | When it was created. |
| `topic_id` | The thread it belongs to. |

Some notes on the body:

- `content` is untrusted HTML from the sender. Sanitize it before rendering, and do
  not pass it raw to a terminal.
- An inbound HTML email keeps its whole body in a Trix attachment that has no
  `filename`. Render it as the body and do not list it as a file.
- An entry can have no body, and a `404` on one message does not mean the thread is
  gone.

## 4. Open the thread's web page

Open the posting's `app_url` (or the topic's `app_url`) in the browser. For a plain
thread this is `https://app.hey.com/topics/TOPIC_ID`. A single entry also has its own
`app_url`. The browser uses its own HEY web session, and the OAuth token plays no part
in this step.

Opening the page in the HEY web app is likely to mark the thread seen there. hey-cli's
TUI describes the web app as marking a topic seen after it renders it. This is a
property of the web app, not of the API calls above.

## 5. Mark a thread as seen

```http
POST /postings/seen.json HTTP/1.1
Host: app.hey.com
Authorization: Bearer ACCESS_TOKEN
Accept: application/json
Content-Type: application/json

{ "posting_ids": [4471829] }
```

- The IDs are posting IDs (`postings[].id` from step 2), not topic or entry IDs.
- The request takes several IDs at once.
- A `200` with no body means success.
- `POST /postings/unseen.json` with the same body marks threads unseen again.

## 6. Search the Imbox

```http
GET /advanced_search.json?q=kitchen+remodel&refine%5Bin%5D=imbox HTTP/1.1
Host: app.hey.com
Authorization: Bearer ACCESS_TOKEN
Accept: application/json
```

- `q` is the words to search for.
- `refine[in]=imbox` limits the search to the Imbox. Other `refine[...]` parameters
  (`from`, `to`, `subject`, `date`, `label`, …) narrow it further.
- The next page, if any, is in the `Link` response header (`rel="next"`). Pass its `page`
  parameter back as `&page=PAGE`.

The response lists the matching threads:

```json
{
  "matches": [
    {
      "topic": { "id": 501, "name": "Kitchen remodel quote", "updated_at": "2026-11-24T09:12:03Z",
                 "app_url": "https://app.hey.com/topics/501" },
      "posting_id": 4471829,
      "entries": [
        {
          "id": 5512,
          "summary": "The cabinets arrive on Tuesday",
          "creator": { "id": 88, "name": "Marcus Brody", "email_address": "marcus.brody@example.com" },
          "alternative_sender_name": null
        }
      ]
    }
  ]
}
```

| Field | Meaning |
| --- | --- |
| `topic` | The thread, as a `Topic`. This client reads `id`, `name`, `updated_at` and `app_url`. |
| `posting_id` | Your posting of the thread, if any. |
| `entries` | The entries that matched, as summaries without bodies. This client takes the sender (`alternative_sender_name`, else `creator`) and `app_url` from the first one. |

This client shows one row per topic ID and drops a topic that appears again. The fields come from the `AdvancedSearch` operation in the HEY SDK's spec
(`spec/hey.smithy`).

## Reading and marking seen are separate

hey-cli treats reads as having no effect on the seen state. Its TUI reads a thread with
`GET /topics/{id}`, `GET /topics/{id}/entries` and `GET /messages/{id}`, and then sends
`POST /postings/seen.json` itself, as a separate request, after it has opened the thread
(`markPostingSeen` in `internal/tui/mail.go`). It sends the request only when the posting is
not already seen and not bubbled up, "the way the web app beacons an observation after it
renders a topic". A thread loaded only in part is shown without being marked seen. hey-cli
also has a separate `hey seen` command that sends only this request.

So a client can read the messages without changing the seen state, and mark the thread
seen at a moment of its own choosing:

```text
GET  /imbox.json                 -> postings[] with id, seen, app_url
GET  /topics/{topic_id}          -> entries (summaries)
GET  /topics/{topic_id}/entries  -> more entries (Link: rel="next")
GET  /messages/{entry_id}        -> content (HTML body)
...  the user reads ...
POST /postings/seen.json         {"posting_ids": [posting_id]}
```

The claim that the `GET` requests leave the seen state unchanged comes from the client
side, from hey-cli sending mark-seen as an explicit, separate request. It was not
checked against HEY's server code or by observing a live account.
