# Connectors

This document is the current contract for Yardlet connectors. The Yardlet MCP server that puts connector tools into
harnesses, and the injection paths, are in [AGENT_BROWSER_TOOLS](AGENT_BROWSER_TOOLS.md). Below, "the X section" names a
section of this document by its title.

## 1. Overview

- A connector is a remote MCP server (Streamable HTTP) that an outside service runs. Yardlet signs in once, keeps the
  credentials in Keychain, and offers that server's tools to Claude Code, Codex and ACP harnesses through the Yardlet
  MCP server (`yardlet`). Gmail, Calendar and Drive use Google's remote Workspace MCP servers. Google Analytics
  and Google Ads run inside Yardlet and call Google's REST APIs (the "Google" section).
  Outlook Mail, Outlook Calendar, OneDrive and Microsoft Teams are servers inside the app as
  well: they sign in once per Microsoft account and call Microsoft Graph (the "Microsoft 365" section). The Apple
  connectors (App Store Connect, the Mac's calendars, reminders and contacts, and Xcode) are also servers inside
  the app. App Store Connect calls Apple's REST API with the person's API key, the three Mac connectors use the Mac's
  data once macOS allows it, and Xcode goes through Xcode's `mcpbridge` (the "Apple" section). Mail (IMAP) is one
  more: an account at any other mail service, read over IMAP and sent over SMTP with an app password (the "Mail over
  IMAP" section). A connector can also be
  a program Yardlet runs on this Mac (stdio), from an MCP registry or another app's settings, once the person has seen
  what it runs and said yes (the "Programs on this Mac" section).
- Besides its own directory, Add connector lists the public MCP registries' servers and searches them (the
  "Registries" section).
- **Every harness and account gets the same connectors.** Claude Code keeps claude.ai connectors and `claude mcp add`
  entries separately for each config folder (`CLAUDE_CONFIG_DIR`), so with several Claude accounts each account has
  different connections. Yardlet adds its connectors per process (Claude `--mcp-config`, the Codex thread `config`, ACP
  `mcpServers`), so a task in any harness and account gets the same connectors. Nothing is written to the user's
  settings files, so removing Yardlet leaves no trace.
- Tokens never leave the Yardlet process. The harness calls through `yardlet-mcp`, and Yardlet is the one that sends
  requests to the remote server. Tokens are not written to harness settings files either.
- Connecting and managing happen in Settings → Connectors; turning a connector on or off per task and reconnecting
  happen in the composer's "+" → "Connectors" (the "UI" section).

## 2. Connection types

| Type | When | Behavior |
|---|---|---|
| OAuth (dynamic registration) | The server asks for sign-in with a 401 and supports dynamic client registration | The steps below |
| OAuth (your own client) | No dynamic registration (Slack, Zoom, a GitHub OAuth app the user registered) | The steps below, with the user's client ID (and secret) and a fixed redirect in place of step 4 |
| GitHub device code | GitHub, when the build has the client ID of Yardlet's GitHub OAuth app | The "GitHub sign-in" section |
| Access token | Servers without dynamic registration (GitHub personal access tokens and others) | Sends the pasted value as `Authorization: Bearer` |
| Key in a header | A registry server that names its own header for the key (`x-api-key`) | Sends the pasted value as is in that header (`tokenHeader`), not in `Authorization` |
| Key in the address | Servers that take the key as a query (Browserbase `browserbaseApiKey`) | Adds it to the address on each request. It is not in the saved address or headers |
| No authentication | The server answers without a 401 | Connects as is |
| Google account | Gmail, Google Calendar, Google Drive, Google Analytics and Google Ads | The "Google" section |
| Microsoft account | Outlook Mail, Outlook Calendar, OneDrive and Microsoft Teams | The "Microsoft 365" section |
| App Store Connect API key | App Store Connect | The `.p8` key file, the key ID and (for a team key) the issuer ID. The "Apple" section |
| macOS permission | Apple Calendar, Apple Reminders and Apple Contacts | macOS asks once when it is turned on. The "Apple" section |
| App password | Mail (IMAP): Naver, Daum, Kakao, NAVER WORKS, iCloud, Yahoo, AOL, Zoho, Fastmail, Proton Mail Bridge or any IMAP server | The address and an app password the service made; Yardlet signs in to IMAP and SMTP once to check. The "Mail over IMAP" section |
| App on this Mac | Xcode | No sign-in. Xcode's `mcpbridge` provides the tools. The "Apple" section |
| Program on this Mac | A registry package (`npx`, `uvx`, `docker run`) or a program another app's settings start | Runs after the person confirms what runs; its arguments and environment values are in Keychain. The "Programs on this Mac" section |

OAuth steps (the MCP authorization spec):

1. Send `initialize` without a token and get a 401. Read `resource_metadata` and `scope` from
   `WWW-Authenticate: Bearer`. A connector with its own client signs in first, without waiting for a 401. Some servers
   answer `initialize` and `tools/list` for anyone and refuse only `tools/call`, so otherwise the connector would show
   "Connected" and then fail on a call. A connector without its own client connects to such a server without a
   sign-in; its first refused call marks it "Needs sign-in", and Reconnect then signs in.
2. Protected resource metadata (RFC 9728): the address the header points to, else
   `/.well-known/oauth-protected-resource<path>`, then the root. Its `resource` must be the server: the same scheme,
   host and port, and the server's path at or under the resource's, as the MCP SDKs compare them (many servers name
   their origin). Metadata naming anything else is not used, and the sign-in stops with "The server asked to sign in
   for another address" (RFC 9728 §3.3). For a server without the metadata (Atlassian), the server's origin is taken
   as the authorization server (the legacy fallback).
3. Authorization server metadata (RFC 8414, OpenID): with an issuer path, the two path-inserted forms and OpenID after
   the path; without one, the two root forms. A trailing `/` on the issuer (for example `https://accounts.google.com/`)
   is not a path. When the authorization page is on another site than the server (`mcp.example.com` sending the
   person to `github.com`; `mcp.linear.app` and `linear.app` are one site), Yardlet asks first, naming both hosts,
   since what the person allows there goes to the server. A site is approximated without a public suffix list: the
   last two labels, or three under a country code's common second level (`co.uk`, `co.kr`), and a host under a shared
   hosting suffix (`vercel.app`), an IP address or `localhost` is a site only with itself
   (`ConnectorOAuth.sameSite`). A directory entry still at its own address does not ask about a page host checked for
   it (`ConnectorPreset.signInHosts`, the "Directory" section); another host, or the entry at another address, asks.
   Cancel ends the sign-in as Cancel on the page does, before a client is registered. Continue is kept for that server
   address and page host (`approvedSignIn`), so signing in again does not ask again. Metadata whose authorization page
   is not a web page (https, or http on this Mac) is not used (`ConnectorOAuth.isSignInPage`), since the browser is
   asked to open that address as it stands.
4. Client:
   - Dynamic client registration (RFC 7591): every sign-in registers a new redirect URI, `/callback` on a random port of
     `127.0.0.1`. If the server accepts `none`, it is a public client; otherwise it uses whichever of
     `client_secret_post` and `client_secret_basic` the server accepts.
   - Your own client: no registration. The redirect URI is the fixed `http://127.0.0.1:47823/callback` (the value the
     user enters in the service's app settings; Slack apps and OAuth clients of the web application type must match it
     exactly, port included). Without a secret it is a PKCE public client (`none`, Slack's PKCE app). With one, the
     secret is sent in the form when the server accepts `client_secret_post` or does not say which method it takes
     (GitHub), and as Basic when it accepts only `client_secret_basic`.
5. Open the authorization page in the default browser with authorization code + PKCE S256, `state`, `resource` (RFC
   8707), `scope` (the connector's scope, else the header's value, else the metadata's `scopes_supported`) and the
   directory entry's extra authorization parameters. The user's existing browser sign-in is used as is, and Yardlet
   never sees the password.
6. When the loopback listener gets the first `GET /callback` that carries this sign-in's `state`, it returns a
   "Connected to Yardlet" page and brings Yardlet to the front. A request without that `state` is answered 404 like any
   other path and the wait goes on: any page open in the browser can send one. The listener holds its port alone while
   it waits. It ends if nothing arrives within 5 minutes or the user cancels. Cancel on the authorization page
   (`error=access_denied`) is the same as "Cancel" in Yardlet and is not kept as an error
   (`ConnectorOAuthError.declined`).
   On Windows the listener is a Winsock socket on `127.0.0.1` (`WindowsOAuthLoopback`), the authorization page opens
   through `WindowsShellOpening`, and a sign-in on another site asks in a dialog in the main window. Google,
   Microsoft, Slack and Zoom share one fixed port, so a second sign-in says that another one still waits.
7. A token request gets the access and refresh tokens, which are stored in Keychain, and then `initialize` and
   `tools/list` are sent again.

Directory entries that need your own client or a token (Slack, Browserbase and GitHub in a build without device code
sign-in) do not start connecting without one; they show "Connect with an OAuth client of your own or an access token."
(no request is sent). Disconnect removes only the token and keeps your own client, so connecting again signs in right
away. Remove deletes everything.

Reconnect (`ConnectorCenter.reconnect`) signs in anew even when the saved OAuth sign-in still works, and keeps using the
saved token until it stores the new one. Where to sign in comes from asking the server once without a token. So a
cancelled reconnect does not change the connection, the tools or the row's place in the settings list. A reconnect that
fails for another reason (a time-out, a different account) and a tool reload also leave the connection and tools as they
are; that row keeps "Connected" and its place and shows the reason in one line (the "UI" section). Only the user can
change a pasted token, so reconnecting leaves it as it is.

Token refresh: when the token expires within 1 minute, it is refreshed before the call. When the server returns 401, it
is refreshed once and the request is sent again. Only one refresh runs at a time, so servers that rotate refresh tokens
do not get tangled (`ConnectorSession`).

- Before a refresh, the Keychain item is read again. If another copy of Yardlet (same bundle ID) has already refreshed
  and stored a token that expires at the same time or later, that token is used without a request. A refresh result is
  stored only over the value it was made from (it is not stored if a newer value arrived in the meantime or the
  connector was removed).
- On a refusal (`invalid_grant`, or another 4xx such as an unknown client), Keychain is read again at once and once more
  1 second later. Slack answers a refused refresh with HTTP 200 and `{"ok": false, "error": …}`, so `invalid_grant`,
  `invalid_refresh_token`, `token_revoked`, `token_expired`, `invalid_auth` and `account_inactive` are refusals with a
  2xx status too. If another copy has just changed the token, that one is used; only if not does the call become a tool
  error saying to sign in again. The connector becomes "Needs sign-in".
- Temporary failures (transport errors such as no network or a time-out, 5xx, 408, 429, `temporarily_unavailable` and
  `server_error`, a 2xx with neither a token nor one of the refusal codes above) are retried after 1 and 2 seconds (three tries in all). If it still fails, only
  that call becomes a tool error saying the sign-in could not be renewed just now, and the connector stays connected.
  The next call refreshes again. This keeps a temporary error right after sleep from turning into "Needs sign-in".

MCP session: later requests carry the `Mcp-Session-Id` the server gave and the negotiated `MCP-Protocol-Version`. If the
server forgets the session (404), Yardlet initializes once more. A reply is JSON or a short event stream; notifications
inside the stream are skipped, and the response with the same `id` is used.

## 3. Directory

The directory (`ConnectorPreset.all`) is a list of remote MCP servers that anyone can use. Each entry sets its sign-in
type, confirmed with unauthenticated public requests (`initialize` without a token, protected resource metadata,
authorization server metadata) and the service's public docs. It is not confirmed by signing in, by a dynamic
registration POST or by a token request. Even when a registration endpoint exists, this method cannot tell whether the
service accepts only some clients, so only services confirmed through public docs were left out. If a service refuses
registration, the connection error shows the reason the service gave.

| Sign-in | Services |
|---|---|
| Dynamic registration OAuth | Linear, Notion, Atlassian, Sentry, Asana, ClickUp, monday.com, Todoist, Airtable, Miro, Dropbox, Intercom, Zapier, Pipedream, Composio, Make, Granola, Fireflies, Gamma, Basecamp, Teamwork, Lucid, PandaDoc, Fathom, DeepL, Mobbin, Apollo.io (read-only), Attio, Customer.io, Klaviyo, MailerLite, Ahrefs, Semrush, Similarweb, Amplitude, Mixpanel, GitLab, Supabase, Neon, Prisma Postgres, Netlify, Cloudflare, PostHog, Semgrep, Postman, Jam, CircleCI, BrowserStack, BugSnag, Swagger, Zephyr, Grafana, Honeycomb, Axiom, Statsig, Port, Aiven, Upstash, Algolia, Contentful, Sanity, WorkOS, Apify, Mapbox, Stripe, PayPal, Square, Mercury (read-only), Webflow, Wix, Ramp (read-only), Brex (read-only), Paddle, Beancount.io, Hostinger, Tavily, Perplexity Computer |
| No authentication | Exa, Hugging Face, Context7, DeepWiki, OpenAI Docs, Microsoft Learn, AWS Knowledge, Cloudflare Docs, Twilio Docs, the Figma desktop app server (`http://127.0.0.1:3845/mcp`, turned on in Dev Mode). Exa, Hugging Face and Context7 allow more after a sign-in, but Yardlet does not ask for one |
| Your own OAuth app | Slack (the "Slack" section), Zoom Meetings, Zoom Team Chat, Zoom Docs |
| Google account | Gmail, Google Calendar, Google Drive, Google Analytics, Google Ads (the "Google" section) |
| Microsoft account | Outlook Mail, Outlook Calendar, OneDrive, Microsoft Teams (the "Microsoft 365" section) |
| Apple | App Store Connect (API key), Apple Calendar, Apple Reminders and Apple Contacts (macOS permission), Xcode (`mcpbridge` on this Mac) (the "Apple" section) |
| App password | Mail (IMAP), any number of accounts (the "Mail over IMAP" section) |
| GitHub | GitHub (`https://api.githubcopilot.com/mcp/`): device code sign-in (the "GitHub sign-in" section), a personal access token or your own OAuth app |
| Key in the address | Browserbase (`https://mcp.browserbase.com/mcp`, key in Keychain) |

- Sign-in on another site: most entries sign in on their server's own site. Nine send the person to another domain
  of the same service, read from their public protected resource and authorization server metadata and
  kept on the entry (`ConnectorPreset.signInHosts`), so connecting them does not ask (the "Connection types" section,
  OAuth step 3): Todoist (`todoist.com`), Fathom (`fathom.video`), GitHub with your own OAuth app (`github.com`), Mobbin
  (its Supabase project's host, not all of `supabase.co`), BugSnag (`oauth.bugsnag.com`), Aiven (`console.aiven.io`),
  Pipedream (`mcp.pipedream.com`), Semgrep (`login.semgrep.dev`) and Swagger (`auth.swaggerhub.com`). When a service
  moves its sign-in to a host not on its entry, Yardlet asks until the entry is checked again.
- Order: widely used services (Linear, Notion, Slack, the five Google services, the four Microsoft services, the three
  Mac services, GitHub,
  Browserbase, Atlassian, Sentry) → work and planning → sales, marketing and product analytics → development and
  operations (Xcode and App Store Connect first) → payments and sites → Figma desktop → search and docs. Within a group,
  services added later come after the earlier ones. An entry's symbol (SF Symbol) is used before the service icon
  arrives and when it cannot be fetched (the "Icons" section). The directory search narrows the list by name.
- Xcode appears in the list only when this Mac has `mcpbridge`, and App Store Connect only when the build can sign
  tokens (`ConnectorCenter.isAvailable`).
- Asana uses `/mcp`, which supports dynamic registration. The new address (`/v2/mcp`) needs an app registration.
- Mercury (`https://mcp.mercury.com/mcp`) is read-only. The directory entry's scope is `read offline_access`, so even
  when the server also lists write scopes, Yardlet asks only for reading and a refresh token
  (docs.mercury.com/docs/connecting-mercury-mcp). The tools for payment requests, transfer requests between accounts,
  creating and editing categories, and transaction notes lack that scope and do not appear in the list. "Read-only"
  shows under the Mercury line in the Add connector sheet. Sign-in follows the OAuth steps in the "Connection types"
  section as they are. Mercury accepts public client dynamic registration and PKCE `S256`, and keeps its protected
  resource metadata only at the root (`/.well-known/oauth-protected-resource`).
- Pipedream (`https://mcp.pipedream.net/v2`), Composio (`https://connect.composio.dev/mcp`) and Make
  (`https://mcp.make.com/v2`) reach many apps through one sign-in, as Zapier does. Each runs its own server and answered an
  unauthenticated GET with 401 and OAuth metadata that has a registration endpoint and PKCE `S256`.
  Pipedream keeps its protected resource metadata only at the root; Make takes `client_secret_post` alone, which
  dynamic registration already handles. IFTTT (`https://ifttt.com/mcp`, GET 200) and Activepieces
  (`https://cloud.activepieces.com/mcp`, GET 405) also publish registration metadata, but a GET could not show whether they
  ask for a sign-in before listing tools, so they are left to a registry search until a connection is tried. Merge Agent
  Handler's docs sign in with Merge's own command-line tool first; n8n, Klavis, Arcade and Gumloop give each person or
  workspace its own address, so they are added by URL.
- Zoom (`https://mcp.zoom.us/mcp/{meeting,chat,canvas}/streamable`, developers.zoom.us/docs/mcp/servers) has one server
  per product. Its servers answer an unauthenticated `initialize` with 401 and protected resource metadata that names
  `https://zoom.us` as the authorization server, which has no registration endpoint and takes the secret only as Basic
  (`client_secret_basic`) with PKCE `S256`. So each product signs in with a Zoom app of the person's own (a
  General app, user-managed) and the fixed loopback redirect, which Zoom accepts for native clients. The three entries
  ask only for the read scopes of their server's `scopes_supported`: meetings, their assets and recordings; Team Chat
  messages, channels, contacts and files; and Docs files, exports and comments (`canvas:write:file_search` searches and
  writes nothing). The Zoom page in Add connector takes the client once, adds the products picked, and signs each in
  in turn. A product the account's plan lacks still connects, and its tools answer with Zoom's reason.
- On Windows, going back or closing Add connector while an account is still being checked lets the check end: an accepted
  account is listed, and a refusal is told above the list the person went to (`WinUI/ConnectorLateWords.swift`).
- Forty services pass the same unauthenticated checks: each server answered `initialize`
  without a token with 401 (Teamwork answers it and refuses a GET with 401), and its protected resource metadata,
  authorization server metadata, registration endpoint and PKCE `S256` were all public. No registration POST, sign-in
  or tool call was made, so whether each service accepts Yardlet's registration and loopback redirect is learned on the
  first connection. They are Basecamp, Teamwork, Lucid, PandaDoc, Fathom, DeepL and Mobbin (work and planning);
  Apollo.io, Attio, Customer.io, Klaviyo, MailerLite, Ahrefs, Semrush, Similarweb, Amplitude and Mixpanel (sales,
  marketing and product analytics); CircleCI, BrowserStack, BugSnag, Swagger, Zephyr, Grafana, Honeycomb, Axiom,
  Statsig, Port, Aiven, Upstash, Algolia, Contentful, Sanity, WorkOS, Apify and Mapbox (development and operations); and
  Ramp, Brex, Paddle, Beancount.io and Hostinger (payments and sites).
  - Scopes: each asks for what its server lists (step 5 of the OAuth steps), except three whose lists reach payments,
    cards, bank accounts, purchases or sending. For those, Yardlet's product scope is reading, and the directory entry
    fixes a few read scopes picked from the server's own `scopes_supported`: Ramp `transactions:read business:read
    cards:read`; Brex `openid offline_access users.readonly expenses.card.readonly accounts.cash.readonly`; Apollo.io
    `read_user_profile app_scopes people_match organizations_enrich contacts_search`. These sets are a choice made from
    public metadata, not one confirmed by a sign-in: tools that need another scope do not appear or answer with the
    service's reason. "Read-only" shows under these lines in the Add connector sheet, as for Mercury.
  - Some servers list write scopes that the person grants or refuses on the service's own sign-in page: Customer.io
    sends messages only with `write:live`, which an account admin must also allow (docs.customer.io/ai/mcp/get-started),
    and PandaDoc asks what the assistant may access. Brex's MCP needs an account admin to turn on its early access first.
  - PandaDoc's authorization server takes only `client_secret_post` and `client_secret_basic`, which dynamic
    registration already handles, as for Make.
  - Amplitude (`mcp.eu.amplitude.com`), Mixpanel (EU and India) and Port (`mcp.us.port.io`) run a server per region. The
    directory has their default server; an account in another region adds that region's address under "Another MCP
    server". Yardlet has no region control.
- Perplexity Computer (`https://www.perplexity.ai/rest/computer/mcp`, docs.perplexity.ai, "Computer MCP server") is
  Perplexity's hosted Computer agent, so a task can hand it work, answer its questions and approvals, and read its
  threads and files. It has no other official interface for this. Its server answers an unauthenticated `initialize`
  with 401 naming the scope `asi:query`; its protected resource metadata names the server address itself as the
  authorization server, whose path-inserted RFC 8414 metadata has a registration endpoint, public clients (`none`) and
  PKCE `S256`, with the sign-in page on `www.perplexity.ai`. So it is an ordinary dynamic registration entry with the
  loopback redirect, and nothing is added or signed in until the person presses Connect. Perplexity refuses its API
  keys here and charges the signed-in account's Computer credits. Its tools go through the same naming, approval,
  response limits and MCP Code Mode as any remote connector; Yardlet adds nothing for its asynchronous task
  extension, and a long run is followed with its own thread-reading tool.
- Twilio Docs (`https://mcp.twilio.com/docs`, twilio.com/docs/ai/mcp) searches and reads Twilio's public API
  documentation without a sign-in (`twilio__search`, `twilio__retrieve`). It has no account's messages or calls, which
  need Twilio's API keys and are not in the directory.
- A server that is not in the list is added by its address under "Another MCP server" in Add connector, or found in the
  registries (the "Registries" section).

Not included:

- Servers that accept only approved clients: Vercel, Canva and remote Figma (`mcp.figma.com`, which accepts only clients
  approved by the client name given at registration). Yardlet does not work around this by giving another app's name.
- Servers without a registration endpoint, which need an app registration for each client: Box, HubSpot, Asana
  `/v2/mcp`.
- Google's official MCP servers (`gmailmcp`, `calendarmcp` and `drivemcp.googleapis.com`): they need the Workspace
  Developer Preview. Instead, Yardlet runs servers with the same tool names itself (the "Google" section). Google's
  Analytics and Google Ads MCP servers run locally with Python and Application Default Credentials; Yardlet calls the
  same APIs with the account's Google sign-in instead.
- Microsoft's own MCP servers: Work IQ follows each tenant's Microsoft 365 Copilot licensing and admin policy, and
  Microsoft says its earlier per-product servers are not for new projects. Yardlet runs its own servers on Microsoft
  Graph instead (the "Microsoft 365" section).
- Unofficial Google addresses, Gmail and Drive relay servers run by other companies, and reading Slack or GitHub tokens
  from other apps.
- App Store Connect MCP servers made by other companies: their code would hold the API key. Yardlet calls Apple's API
  directly (the "Apple" section).
- Notes and Messages on the Mac: macOS has no public way for an app to read that data.
- Aside: its terms forbid using its name or branding without written permission and limit building on it, so Yardlet
  has no Aside entry and does not look for its program. A person can still add their own Aside server like any
  other program or address.
- Codex runtime plugins (documents, spreadsheets, presentations, pdf, browser and others), computer-use and node_repl:
  they are not connectors, so they stay in Codex as they are.

### Registries

Add connector also lists the servers of two public MCP registries, which share the `server.json` format: the GitHub MCP
Registry (`https://api.mcp.github.com/v0.1/servers`, the list VS Code shows, sorted by GitHub stars) and the official MCP
Registry (`https://registry.modelcontextprotocol.io/v0.1/servers`). Yardlet keeps no list of its own for them.

- Reading: the GitHub registry's list, 50 a page, when Add connector opens, and the next page as the person scrolls to
  the end; both registries for a search (`search=`, 30 each; the official one with `version=latest`), 0.4 seconds
  after typing stops. The official registry asks host apps to read it through a subregistry and to scrape it rarely,
  so Yardlet asks it only with a search. Answers stay in memory for 6 hours; nothing is written to disk. Requests are
  GETs with the search words alone.
- Counts: the GitHub registry lists 648 servers; 481 have a Streamable HTTP remote (410 with no key, 60
  with one key, 11 with an address per account) and 156 only a package. The official registry lists 50,910 latest
  entries (50,243 active): 32,575 with a Streamable HTTP remote (29,266 with no key, 3,020 with a key, 289 with an
  address per account) and 16,334 with only a package; across all its packages, npm 12,078, PyPI 4,729, Docker 1,264 and MCP bundles
  1,984. Unauthenticated GETs of each remote's metadata found, for the GitHub registry's 470 fixed addresses,
  285 with dynamic registration OAuth, 82 that answer without a sign-in, 59 that take one key, 7 that need an app of
  the person's own, 7 that accept only a client metadata document and 24 that did not answer; for 500 of the official
  registry's 32,290 fixed addresses chosen at random, 29.8% dynamic registration, 48.8% no sign-in, 9.8% one key,
  8.4% no answer. So Yardlet connects about 426 of the GitHub registry's servers by itself or with a pasted key, and
  roughly 88% of the official registry's remotes, plus programs after the person confirms them.
- What a registry says is someone else's data. An entry is kept only when its name matches the registry's pattern
  (`namespace/name`, 200 characters at most) and it is not marked deleted or deprecated. Titles and descriptions become
  one line of plain text (control, format and direction characters dropped, 80 and 240 characters at most) and are
  shown to the person, never given to a model. Addresses must be https with a host and no user info; package names,
  versions, flags, header and variable names must match their formats; an answer over 8 MB or with more than 200
  entries is not read past that. Packages from an npm or PyPI registry other than the public one are not run.
- What connecting asks (`MCPRegistryEntry.Reach`):
  - A Streamable HTTP remote with no required header connects like one added by URL: sign-in in the browser if the
    server asks (the "Connection types" section), or none.
  - A remote with one required header takes a pasted key: `Authorization: Bearer` when the registry gives that form,
    otherwise as is in the named header (`x-api-key`).
  - A package (npm, PyPI or a Docker image, stdio) opens its page (the "Programs on this Mac" section).
  - The rest say why in one line: only the old SSE transport, an address each account fills in, several headers, a
    package kind Yardlet does not run (MCP bundles, NuGet, Cargo, or bare runtime arguments whose meaning the format
    does not fix), or Docker options beyond environment variables, a loopback port and the container's own lifetime.
- Order: without a search only remotes show, the service's own first (the namespace is a domain the registry
  verified, such as `com.notion`, and the remote's host is under that domain by the public suffix list), then keys
  after sign-ins, entries in both registries, stars and title. With a search, programs and those that cannot be
  connected show too. Entries at a directory service's address are left out, since the directory shows them.

### Programs on this Mac

A connector can be a program Yardlet starts on this Mac and talks to over standard input and output (stdio): a
registry package, a server that another app or harness starts (the "Harnesses' own servers" section), or an agent's
own server found on this Mac (below).

- **Nothing runs before the person confirms.** The program's page shows where it comes from (the registry name and its
  source repository, or the app whose settings had it), the exact command line, the values it needs (secret ones
  hidden, defaults filled in), and what it can reach: it runs with the person's access to files, the network and other
  apps. Only "Run on this Mac" adds the connector, and the command it adds is the one shown.
- What runs: npm packages as `npx -y <package>@<version>`, PyPI packages as `uvx <package>==<version>`, Docker images as
  `docker run -i --rm [-e NAME …] [-p 127.0.0.1:…] <image>`, with the registry's arguments. Docker's `-e NAME=value`
  passes the value through the environment, so it is not in arguments other processes can see. A registry version is
  pinned when it names one; "latest" or none runs what the package manager resolves. Imported programs run as their
  settings say.
- Storage: the record keeps what to show (`program`: runtime, program, package, version, origin, environment names).
  The arguments and environment values are a Keychain item of kind `program`. Disconnect stops the program and keeps
  that item; Remove deletes it and the connector's folder.
- Starting: the first time a task lists or calls its tools. Yardlet finds the program in the package managers' folders,
  Homebrew, nvm's newest Node, Docker Desktop and the system (a GUI app's `PATH` lacks them). The program starts in its
  own folder, `~/Library/Caches/<bundle ID>/ConnectorPrograms/<connector ID>/`, with only `HOME`, `USER`, `LOGNAME`,
  locale, `TMPDIR`, `SHELL`, `TERM`, a `PATH` that reaches its runtime, npm's and uv's caches in that folder, and the
  person's values; nothing else of Yardlet's environment. A first `npx` or `uvx` downloads the package, so connecting
  waits up to 3 minutes. A missing runtime says what to install (Node.js, uv or Docker Desktop).
- On Windows: `ConnectorPrograms.locate` looks for a program with Windows' endings (`uvx.exe`, `npx.cmd`) in the package
  managers' folders and the machine's current `Path`. npm's own `npx.cmd` and `npm.cmd` start as what they run, Node.js on
  the `npx-cli.js` beside them (`NPMCommandShim`); a newer npm installed globally has an `npx.cmd` of its own in
  `%APPDATA%\npm`, which is found first. Any other batch file is refused. The folder is
  `%LOCALAPPDATA%\Yardlet\ConnectorPrograms\<connector ID>\`, and the environment is the one Windows programs expect
  (`SystemRoot`, `ComSpec`, `PATHEXT`, `TEMP`, `USERPROFILE`, `APPDATA`, `ProgramFiles` and the like,
  `ConnectorPrograms.windowsNames`), `Path`, the caches and the person's values. The arguments and values are sealed with
  DPAPI. Other apps' settings on Windows often start a server as `cmd /c npx …`: Yardlet reads that as `npx …`
  (`ExecutableLookup.withoutCommandPrompt`), so the page shows the program itself, and the same package counts as the same
  server. It leaves a command the prompt has to expand (`%APPDATA%`, `&`) as it is. Windows keeps the folder of a program
  that still runs, so Remove tries again until the program has ended (`ConnectorPrograms.removeFolder`).
- Lifetime: it runs while Yardlet runs and stops when Yardlet quits (its standard input closes), on Disconnect or on
  Remove. Disconnect and Remove close its standard input too, and if it is still running a second later, end it with
  everything it started, such as the server that `npx` or `uvx` runs. Removing the connector deletes what npx and uv
  downloaded for it; Docker keeps the image, and the page says so. Nothing is written to harness or app settings.
- Updates: none on its own. A newer version is added again from the registry.
- Agents on this Mac: Hermes Agent (`hermes`) and OpenClaw (`openclaw`) each serve their messaging conversations
  as a stdio MCP server, so a task can read and answer what reached the person's agent on Telegram, Slack, Discord or
  WhatsApp and settle its open permission requests (`ConnectorLocalBridge`). Add connector lists them under "Agents on
  this Mac" only when their program is in the folders Yardlet searches for programs (the "Starting" item above); the
  check looks at files and runs nothing, and without the program the section does not appear. Choosing one opens the
  same page as any program, and nothing runs until "Run on this Mac". The command is the one their docs give for MCP
  clients: `openclaw mcp serve`, which uses the Gateway in OpenClaw's own settings, and `hermes mcp-serve` when Hermes'
  `mcp-serve` plugin is installed (`~/.hermes/plugins/mcp-serve/plugin.yaml`), else `hermes mcp serve`, the command
  built into Hermes before the plugin. A Hermes that has neither answers with its install line, which shows as the
  connection error. Once added it is a program connector like the others, and the section stops listing it. Other
  agents' local MCP servers are added through a harness's settings or a registry, not listed here.
- Same server twice: a harness that starts the same package itself (`npx|@scope/name` from its settings, without the
  version) keeps its copy, and the program connector stays out of that harness's tasks (`.harnessHasIt`). A program
  without a package is not compared.

## 4. What harnesses see

- One server (`yardlet`) carries the browser tools, the task suggestion, session and scheduled-task tools, and the
  connector tools ([AGENT_BROWSER_TOOLS](AGENT_BROWSER_TOOLS.md) section 2). A connector tool's name is
  `<slug>_<server's tool name>`. The slug is the connector name reduced to lowercase ASCII (at most 20 characters; a
  number is added on a clash, and `browser` is not used). If a name made this way equals one of Yardlet's own tool names
  (`spawn_task` and others), that connector tool is left out of the list.
- **A service with several accounts has one set of tools.** Google's services, Microsoft's and Mail (IMAP)
  (`LocalConnectorService.sharesToolsAcrossAccounts`) offer each tool once under the service's slug
  (`gmail_search_threads`, `calendar_list_events`, `drive_read_doc`, `outlook_send_message`, `mail_get_message`), however
  many accounts are connected, as Composio's, Pipedream's and the community Google Workspace server's tools do. Each takes
  a required `account` (`ConnectorToolNaming.accountArgument`): a JSON Schema `enum` of the addresses of the accounts on in
  that task, with no default, so a call never runs in an account it did not name (mail sent from another address). An
  account added, removed or turned off in a task changes the enum the way it changed the tool list before. A call that
  names no account, or an address Yardlet does not have, is refused before anything is sent (`invalid_arguments`); one
  that names an account turned off in the task is refused as off for this task. The call then goes with that account's
  sign-in and runner, without `account`. With six Google accounts this is 39 tools instead of 234, so neither a
  harness's tool search nor the model chooses among copies of one tool. The slug is the service's own unless another
  connector holds it (`ConnectorToolNaming.accountToolPrefix`). Each account keeps the slug it was given
  (`gmail_<prefix>` for a later one), which now names only the tools it had in conversations from before.
- **A bot sees less.** A bot's session gets only the read-only tools of the mail and calendar accounts its definition
  lists, each `account` narrowed to those, and other connectors count as off for it without being named
  (docs/BOTS.md, "Mail, calendars and the web").
- Names are 43 characters or fewer, because the model API accepts up to 64 and the longest prefix a harness adds is
  Antigravity's `mcp_yardlet_<8 hex>_` (21 characters; Claude Code adds `mcp__yardlet__`). A longer name uses its first
  part and an 8-character FNV-1a of the original name. Characters outside `[A-Za-z0-9_-]` become `_`.
- Titles start with `Linear: …` and descriptions with `[Linear] …`; a tool its service's accounts share starts with the
  service alone (`Gmail: …`, `[Gmail] …`). `inputSchema`, `outputSchema` and `annotations` are exactly what the server
  gave, with `account` added to a shared tool's input and local file support on mail tools. A tool only a server's
  views may call (`_meta.ui.visibility`
  without `"model"`, GitHub's `ui_get`) is left out, and the view a tool names (`_meta.ui`) is taken off the copy a
  harness gets, since Yardlet draws it (the "MCP Apps" section).
- Results pass on the server's `content` items (text, images, audio, resource links and others), `structuredContent` and
  `isError` as they are. The server's JSON-RPC errors and connection failures become `isError` results. Yardlet leaves
  checking a server's arguments to the server; a refusal in the MCP SDKs' own words (TypeScript "Invalid arguments for
  tool …", Python "… validation error for …", JSON-RPC `-32602`) is marked as one (`invalid_arguments`), with each JSON
  issue written as "argument: what is wrong". The tools of Yardlet's own servers (Google, Microsoft, Apple) are checked
  against the schemas Yardlet lists them with, as Yardlet's other tools are ([AGENT_BROWSER_TOOLS](AGENT_BROWSER_TOOLS.md)
  section 2).
- One call has one time limit, 150 seconds (`AgentToolTimeLimits.connectorCall`), for everything it takes: renewing the
  sign-in, initializing the server, a new session when the server forgot the old one, and the call. `yardlet-mcp` waits
  longer for the app (31 minutes, since a call may wait on a card), so the app's answer comes first. Past the limit
  Yardlet cancels the request: a read (`readOnlyHint: true`) answers that calling again is safe, and any other call
  that whether it took effect is unknown (`outcome_unknown`). A read the server could not answer (connection lost, timed out, HTTP 502–504) goes once more within
  the limit; a call that changes something never goes twice, and its failure says whether it went out at all.
- Injection: harnesses with an injection path always get the Yardlet MCP server. A task started with the browser tools
  off gets only the other tools, and a call to a browser tool returns an error that points to the setting.
- Tool lists are kept in `connectors.json`, so a session start does not wait for the network. A list older than 12 hours
  is read again in the background when a session asks for the list. Workspace services refresh their remote catalogs. Services with built-in tools, including Analytics and Ads, do not ask a server, and Xcode's list is not read again, so that a re-read alone never launches Xcode
  (the "Apple" section).
- A call to a connector turned off in this task becomes an "off for this task" tool error at once. A call to a connector
  that needs sign-in returns an error saying that signing in again in Yardlet Settings → Connectors makes the same tool
  work again.
- Tool rows: tool rows in the conversation show the connector's name and icon instead of the `yardlet` server name, and
  for a tool its service's accounts share, the account the call names ("Gmail · person@example.com: send message").
  Request cards name it too: Claude Code's in their title ("Allow Claude to send an email from …?"), Codex's on a line
  under its own words ("Account: …"). A name from before the accounts shared their tools (`gmail_work_send_message`)
  still reads as its account's (`ConnectorToolLabels`).
- The server's instructions (`AgentToolCatalog.serverInstructions(services:)`) name the kinds of services the task had
  connected when it started (`YARDLET_TOOLS_SERVICES`; "Gmail, Google Calendar, Linear"), never an account, and stay
  under about 1,000 characters: Claude Code keeps 4,096 of them, and Codex's code mode repeats them with every tool.
  What each browser tool does, such as naming a tab or element to the person by its title or label, is in its own
  description; the sign-in rule stays in the instructions ([AGENT_BROWSER_TOOLS](AGENT_BROWSER_TOOLS.md) section 2).
  Claude `mcp__yardlet__linear_create_issue` → "Linear: create issue", Codex `yardlet · linear_create_issue` → "Linear ·
  create_issue". `ConnectorToolLabels` makes the labels from the current connector list. Old rows of a removed connector
  show the original name.

## 5. Tool lists of running tasks

When a connector is connected, disconnected or signed in again, or turned off or on in a task, running tasks get the
changed list too. Claude Code tasks get it from their next turn; tasks in other harnesses, when they next start or
resume.

- `yardlet-mcp` announces `tools.listChanged: true` in `initialize`.
- The socket between the app and the server (one request and one reply per connection) has `tools/watch`.
  - Replies to `tools/list` carry a `fingerprint` that the app computes (FNV-1a over the sorted-key JSON, and the tool
    count). Only the app computes fingerprints, so the server never re-encodes a list that crossed the socket to compare
    it, which could make notifications repeat.
  - Once 3 seconds have passed since the client first got the list, the server sends `tools/watch` with the fingerprint
    of the list the client has. The 3 seconds let the checking process that Codex `mcpServerStatus/list` starts end
    before then, so the app does not hold a connection open for that process.
  - If the task's current list differs from that fingerprint and the task is between turns, the app answers
    `{"changed": true}`. Otherwise it holds the request and answers `{"changed": false}` after 60 seconds, and the
    server asks again.
  - When the server gets a changed answer, it sends `notifications/tools/list_changed` and does not ask again until the
    client fetches the list again. So a client that does not re-read (Codex) hears it only once. Notifications are at
    least 2 seconds apart.
  - If the app cannot be reached or the token is refused (a token from an earlier run of the app), the server waits,
    starting at 15 seconds and doubling up to 5 minutes, and asks again.
- Inside the app:
  - `ConnectorCenter.onToolsChanged` calls `AgentToolBroker.toolsMayHaveChanged()` whenever the connector list or a
    per-task choice changes.
  - The broker gathers changes that arrive within 300 ms, then recomputes the current list's fingerprint for each
    watched task and answers only those that differ.
  - Tasks in a turn (`running`, `waitingForApproval`) get no answer. When `AppModel` reports the end of that task's turn
    (`ready`, `completed`, `failed`, an error event) with `taskTurnEnded`, the answer goes then. Calls to a connector
    turned off in this task are refused at once regardless.
- A tool whose name and description are unchanged is identical down to the byte. The list is built in the same order
  with the same transformation, and nothing is announced when the fingerprint is the same. Nothing is announced either
  when the server list re-read every 12 hours is the same.
- **Tools of a connector that needs sign-in again stay in the list.** This applies only to connectors that connected at
  least once and read their tools (they have `toolsUpdatedAt`). Calls return a "Needs sign-in" error, and reconnecting
  does not change the list, so the same tools work again at once in every harness, Codex included. Those that never
  connected (a service left out in the Google consent) are not in the list. Connectors the user disconnected are
  removed.
- Per harness:
  - Claude Code: on a notification from a server that announced `listChanged`, it calls `tools/list` again and uses the
    new list from the next model request. Changes during a turn are announced after the turn ends, so they apply from
    the next turn.
  - Codex: the App Server only logs this notification. `config/mcpServer/reload` and `thread/resume` of a thread already
    loaded do not restart a server whose settings are the same. So the task gets the new list when it is next opened
    (resumed). Unloading and reloading the thread (`thread/unsubscribe` and `thread/resume`) could lose background
    terminals and is undocumented behavior, so it is not used.
  - ACP harnesses: the notification is sent, but whether each harness follows it has not been checked. The UI says "when
    they next start or resume".
- The browser tools setting (on or off) is fixed when the task starts.

## 6. Harnesses' own servers

When an MCP server that a harness loads on its own and a Yardlet connector point at the same service, the model must not
get the same tools twice.

### Where they are read

When a task is injected (`AppModel.configureAgentTools` → `AppModel.connectorScope(for:)`), Yardlet reads the names and
addresses of the remote servers that the task's harness loads on its own (`ConnectorCenter.scope(for:)` →
`NativeMCPInventory.loadedRemoteServerEntries`). Addresses are normalized to a lowercase scheme and host, without the
default port, a trailing `/` or the query. Stdio servers without an address (such as the Xcode `mcpbridge` a harness
loads) are not subject to the stand-in or the duplicate exclusion below.

- Claude Code: the user servers in the task account's `.claude.json` (inside `CLAUDE_CONFIG_DIR` if set, else
  `~/.claude.json`); the local servers in the entry for the task folder (and the original folder of a worktree), minus
  `disabledMcpServers`; and the approved ones in the folder's `.mcp.json` (`enabledMcpjsonServers` and
  `enableAllProjectMcpServers`: in the project entry, the folder's `.claude/settings(.local).json` and the account's
  `settings.json`).
- Codex: the enabled entries of `[mcp_servers.*]` in `config.toml` in the task's account home.
- Other harnesses: none.

What Yardlet reads from harness settings stays in memory only, and only the parsed result (names, addresses and program
names) is kept, per file modification time. The file contents themselves, headers, environment values and queries are
not kept.

### Claude Code: Yardlet connectors take their place

- A connected Yardlet connector stands in for a harness server with the same address. When a task starts,
  `ConnectorCenter.withYardletStandIns` puts the addresses of the connectors connected at that moment (except Yardlet's
  own services such as Google) into the scope's `yardletServedURLs`. That task gets the Yardlet-side tools, and the
  Claude process drops that server for this process only with `--settings '{"deniedMcpServers":[…]}'`
  (`AgentToolServerLaunch.claudeSettings` → `ClaudeLaunchConfiguration.settings`). Account files are not written.
- There are two entries: the address exactly as the harness settings give it, and `address?*` (when it has a query). The
  CLI matches `serverUrl` with the host case-insensitively and the path and query as a `*` glob, so another path on the
  same host (for example Linear `/mcp/readonly`) stays.
- `deniedMcpServers` is merged from all settings sources, and `--settings` is the flag source among them. Claude Code's
  `mcp_toggle` is not used, because turning a server off with it writes to that folder's `.claude.json`
  `disabledMcpServers` and changes the user's settings. `--strict-mcp-config` is not used, because it drops all user
  servers.
- Why: Claude Code stores MCP sign-ins per config folder. A service registered on the Claude side needs its own sign-in
  for each account, and when the server closes the connection it reconnects only on the next turn, telling the model at
  the start of that turn that the tools went away. A Yardlet connector serves every account, folder and harness with one
  sign-in (Yardlet's Keychain), and when the server closes the connection, Yardlet reopens the MCP session, so the
  harness's tool list does not shift.
- When the Yardlet connector is not connected or needs sign-in, the harness side is used (`.harnessHasIt`). When the
  state changes, sessions already running follow from their next start or resume (`--settings` is a launch argument).
- Tool names change: `mcp__linear__save_issue` → `mcp__yardlet__linear_save_issue`. Permission rules or documents that
  name the old tool need to follow the new name.
- Turning the Yardlet side off with the per-task switch leaves that task without the service (the harness side is
  removed too). That is what the user meant by turning it off for this task.

### Codex and ACP harnesses

- A Yardlet connector with the same address is left out of that task's list, and calls to it return an error saying to
  use the harness's own server. Codex has no verified way yet to drop one server per process (thread).
- Codex plugins (ChatGPT apps) have no address, so they are not subject to the duplicate exclusion. In a Codex task the
  same service can appear both as a plugin and on the Yardlet side (the user turns plugins off in the Codex settings).

### claude.ai account connectors

- Settings → Connectors "Use claude.ai account connectors" (`YardletClaudeAIConnectors`, off by default). When it is
  off, Yardlet puts `ENABLE_CLAUDEAI_MCP_SERVERS=false` in the environment of the Claude Code processes it starts
  (`ClaudeProcessTransport.environment`). When it is on, Yardlet leaves it out, so the CLI default applies (a
  subscription account loads its claude.ai connectors). Nothing is written to the account settings file. Project and
  user `claude mcp add` servers are not affected.
- When it is on, the same service can appear twice, on the claude.ai side and on the Yardlet side. claude.ai connectors
  have no local address, so they are not subject to the duplicate exclusion. The UI text says so.

### Services used elsewhere

- Read in the background when Settings → Connectors opens (`NativeMCPHome.all`): the default Claude sign-in, saved
  Claude accounts, Session Switch account folders
  (`~/Library/Application Support/Session Switch/accounts/*/.claude.json`), the default and saved Codex homes,
  `~/.gemini/antigravity/mcp_config.json` and `~/.gemini/config/mcp_config.json`, and three apps that are not harnesses:
  the Claude app (`~/Library/Application Support/Claude/claude_desktop_config.json`, `mcpServers`), Cursor
  (`~/.cursor/mcp.json`, `mcpServers`) and VS Code (`~/Library/Application Support/Code/User/mcp.json` and
  `Code - Insiders`, `servers`, read with its comments and trailing commas); on Windows the Claude app's and VS Code's
  are under `%APPDATA%` (`OtherAppFolders`). Read only.
- Sources: `claudeAiMcpEverConnected` in each account's `.claude.json` ("claude.ai · account", where the account is the
  address that folder's `oauthAccount` gives, or "address (organization)" for a team organization), plugins in Codex
  homes ("Codex plugin") and ChatGPT apps ("Codex app": the names in the cache Codex left, minus apps its settings
  turned off, and apps missing from the cache by their tool name prefix), and the servers in harness settings.
- What is kept: the server name, the address (without query or user info), a stdio program's path as written and npm
  package name (only scoped packages or ones containing "mcp", so command-line keys are not taken for packages), whether it is
  on, claude.ai connector names, account addresses and organization names, and Codex plugin IDs. Headers, environment
  values, queries, organization IDs and conversation history are not kept.
- Suggestions: services matched to the directory by the same address, the same host, the claude.ai name, the Codex
  plugin name or the stdio package (`ConnectorPreset.isNamed`), https remote servers that are not in the directory,
  with their name and address as they are, and programs (stdio servers) by their name, one row for the same package
  found in several places. Left out: services already connected (Google services by their API address, programs by
  package), the `yardlet` server, servers turned off there, programs inside an app's bundle (`.app/Contents/`, such as
  Codex's `node_repl`, which work only for that app), claude.ai-only entries and apps not in the directory.
- A program's arguments and environment are read only when the person presses "Review…", from that one entry in that
  file (`NativeMCPLaunch.read`, Codex's TOML included), and shown on the program's page; values the settings leave to
  something else (`${input:…}`, `${env:…}`, `${NAME}`) are left empty for the person. They are stored only if the
  person runs it. The file is never written.
- Each row has "Connect in Yardlet": a service that connects in one step is added and connected, a Google service opens
  the Google page, Slack opens the Slack page, and one that needs a key opens that field. A program's row has
  "Review…", which opens its page. "Hide"
  (`YardletConnectorImportDismissed`) folds the section.

### Connecting from a remote desktop

Settings → Connectors in a remote desktop window, on macOS and Windows, offers Add connector and Reconnect when the host
supports connector setup and the paired device has Change settings permission. A row's `…` menu has
Reconnect for a connected sign-in, and Disconnect and Remove… when the host lists them for that connector
(`ConnectorSettingsProjection.remoteMenu`); Remove… asks first with the same words as on the host. Nothing
that acts on the host's own screen, such as its System Settings, is in that menu, and without the
permission it is disabled. The iPhone app's Connectors screen has the same Disconnect and Remove….
Older hosts retain the existing display and on/off controls. The remote form adds network MCP presets or a custom HTTP
server, accepts an access token or a registered OAuth client, and can add Google/Microsoft accounts.
Account providers reuse the host's configured OAuth app when the app fields are left blank. After a
failed attempt, corrected credentials update the same connector; leaving them blank retries the
saved sign-in. An omitted token header preserves the saved header when correcting a token.
Both apps take the form's rules from `RemoteConnectorForm`; on Windows the page is the app's own
(`ConnectorSettings` over the host's list) and the form a dialog (`WinUI/RemoteConnectorDialog.swift`),
which asks about an unexpected sign-in page in place, since only one dialog can be open.

The remote desktop opens its own default browser and loopback listener. The host still performs
discovery, client registration, PKCE, token exchange and secure storage. Browser instructions and
the callback travel only over the initiating connection's encrypted setup exchange; saved credentials
are not copied to the client or exposed in the shared connector list. GitHub's device code appears
in the remote sheet without replacing the host clipboard.

Closing the sheet, losing the connection or Change settings permission, or reaching the five-minute
deadline cancels pending setup. The sheet is free at once, also while the host doesn't answer; the host is told
to cancel, and an answer that comes later is dropped. Programs, local app connections, macOS data permissions,
mail passwords and App Store Connect key files are still set up on the host. Editing a connector's destination also
remains on the host. The wire contract is in [Remote protocol §15.37](REMOTE_PROTOCOL.md#1537-host-accounts-harness-runtimes-and-connectors).

### Antigravity

Antigravity CLI runs over ACP (`agy acp`, from 1.4.11) and gets connectors as the other ACP agents do, through
`mcpServers` of `session/new` and `session/load`.

One `agy acp` process serves several tasks, and it names their servers across the whole process: the first spec under
a name keeps it, and a spec that differs under the same name becomes that name, `_` and the first 8 hex digits of the
spec's SHA-256 (16, then all 64, when that is taken). A session that kept an earlier spec under a name another task's
server now holds could reach that server, so Yardlet gives each Antigravity task's server a name of its own:
`yardlet_` and the first 8 hex digits of the SHA-256 of the task's ID and of what agy is sent (command, arguments and
environment, token included), 16 when another task on the adapter holds those 8 (`ACPProtocol.sessionServerName`).
A task resumed with the same token keeps its name, so agy does not start a second server for it, and a new token gives
a new name; no two specs on a process then share a name. Its tools are
`mcp_yardlet_<8 hex>_<tool>`, which is why connector tool names stop at 43 characters. The CLI keeps each server
name's tool schemas in `~/.gemini/antigravity-cli/mcp/<name>/` and does not remove them.

Because Antigravity CLI packs MCP tools smallest-first into an eager budget that the person's skills, workflows,
subagents and every MCP server share (`customization-token-budget`, 20,000 tokens by default in agy 1.5.17) and leaves
out whole the items that do not fit, listing hundreds of connector tools or full verbose core schemas pushes Yardlet's
largest tools (`create_task`, `update_scheduled_task`, `create_scheduled_task`, `spawn_task`, `run_agent`,
`browser_snapshot`) out of the session.
In Auto, Antigravity gets the shared search and call tools described below. Only its initial tool declarations use
shortened descriptions (`AntigravityCompactTools`). An exact search returns the full description and schema.
With MCP Code Mode set to Off, Antigravity keeps `list_connector_tools`, `call_connector_tool`,
`list_simulator_tools` and `call_simulator_tool` so connected services and simulator actions still fit its shared
budget. The other harnesses list their available tools directly in Off. Both paths use the same per-task checks
and approvals. Antigravity's launch environment omits
the mutable `YARDLET_TOOLS_SERVICES` variable so a task's `mcpServers` spec stays identical across resumes in the same
Yardlet run, and any stale `yardlet-mcp` server restored by `agy` from a previous Yardlet run (`YARDLET_TOOLS_APP_PID`
no longer running) or a released token omits duplicate instructions, returns an empty `tools/list`, and exits cleanly.

### MCP Code Mode

The Windows app has neither the setting nor these tools: a Windows task gets its connector tools as with `Off`.

Settings › General › Tasks › MCP Code Mode (`CodeModePreference`) is `Auto` (the default) or `Off`. Where it is on
for a task, `AgentToolBroker` lists a five-gate structure (`CodeModeToolCatalog`) in place of the task's connector
tools and gateway tools: `spawn_task` and `show_widget` stay as direct tools (they render in the conversation), and the
rest, including `dismiss_task`, go behind three gates: `search_yardlet_tools`, `call_yardlet_tool` and `run_yardlet_script` (the last only on
platforms with JavaScriptCore). All gate tools carry `alwaysLoad`, so Claude Code loads them with the prompt rather
than behind its tool search. Antigravity CLI 1.5.26 and later would otherwise load an ACP client's servers lazily
through `call_mcp_tool`; Yardlet asks it to load its own server eagerly in both settings (docs/AGENT_BROWSER_TOOLS.md,
"Task suggestion tools").

- `search_yardlet_tools` answers in JSON. With `query` or `category`, or neither, it returns
  `{count, groups, tools}`: `groups` counts the matches by Yardlet category or connector prefix,
  or every tool when none matched, and each entry of `tools` has `name`, `category` and `description`, with the whole
  description and `inputSchema` when ten or fewer matched. Larger sets show a summary of the first line. With `tool`,
  it returns that one tool as `[{name, description, inputSchema}]`.
- `call_yardlet_tool` dispatches a single tool call by name and passes through images, long waits and credential
  scrubbing without JavaScript limitations. It refuses `spawn_task`, `show_widget` and the gate tools themselves.
- `run_yardlet_script` runs a JavaScript function body in JavaScriptCore, with no file system, network or timers, whose
  `callTool(name, arguments)` calls a connector or Yardlet tool, up to 20 calls in 30 seconds by default (60 at most).
  Each call is checked and, where the task asks, asked about as a direct call is, and the script's result has keys and
  tokens hidden. `spawn_task` and `show_widget` draw their chip and view from the harness's direct tool call, so the
  script's `callTool` refuses them and `search_yardlet_tools` leaves them out: the agent calls each by its own name so
  the conversation renders them. Not available on Windows or Linux, where JavaScriptCore is absent.

`Auto` decides per task from its harness: never in Codex or Pi, which run their own code mode (Pi reaches an MCP
server's tools from its `codemode` scripts by default); on for Claude Code, Antigravity and the other harnesses. The
list changes when the setting or the connectors do (the "Tool lists of running tasks" section). The setting was a
three-value picker (`Auto`/`On`/`Off`) before: a saved `true` or `"on"` reads as `Auto` and a saved `false` stays
`Off`, converted to the new values when the app starts.

## 7. UI

- **Settings → Connectors:** a one-paragraph introduction (every harness and account) → "Your
  connectors" and "Add connector" (when empty, a single one inside the empty state) → "You use these elsewhere" → "Set
  up in one go" (Google, Microsoft 365, Slack and Zoom, two to a row) → the claude.ai account connectors switch.
  - Your connectors: connected first, then in progress, needs sign-in and error (with a red reason line). The state is a
    dot and one word (`ConnectorSettingsState`), and there is one action button (Reconnect, Connect, Set up…, Try again
    or Cancel). A line under the list says when changes reach tasks (the "Tool lists of running tasks" section).
  - The row's `…` includes connection actions and Remove…, which asks first, naming the connector and its
    account, because it signs out (unless another service of the same account still uses the sign-in). Connecting with
    an access token or with your own OAuth client is there only when the service accepts it (the directory's token and
    client services, or servers outside the directory). For Google services, "Google accounts and services…" opens
    the Google page instead of Disconnect. For App Store Connect, "App Store Connect keys…" opens the keys page, and for
    the three Mac services, "Open Privacy & Security…" opens that pane of System Settings. The menu offers **Reload tools** for connected remote MCP servers, program connectors and Xcode.
    Google, Microsoft 365, Mail (IMAP) and the other Apple connector rows omit this item.
  - A connected connector keeps its place while it signs in again or reloads its tools. If that attempt fails, it stays
    "Connected", and the reason is one gray line (`ConnectorSettingsState.note`, with a help tooltip when it does not
    fit). The Codex app and the Claude app also leave the row as it is in this case. The account rows on the Google page
    and the Slack page do the same.
- **Add connector sheet (`ConnectorAddSheet`):** a service search at the top (by name or ID, ignoring case; "Gmail",
  "Calendar" and "Drive" also find the Google line) → "Connect in one click" (dynamic registration and no-authentication
  services, the three Mac services and Xcode; clicking adds and connects) → "Agents on this Mac" (only when Hermes
  Agent or OpenClaw is installed; "Review…" opens the program's page, the "Programs on this Mac" section) → "Paste a
  key or token" (GitHub and
  Browserbase have a field in the row with "Create a token on GitHub" or "Find your API key", and for App Store Connect
  "Set up…" opens its own page) → "Needs an OAuth app of your own" (folded by default) → "Another MCP server" (add by
  URL, with sign-in details in a folded optional field). When the search finds nothing, only a one-line hint and adding
  by URL remain. "From MCP registries" comes last (the "Registries" section), since that list grows as it is scrolled and
  whatever stood below it could not be reached: rows with the title, the service's domain when it publishes the server
  itself, the description and what connecting needs, and Connect, a key field, "Review…" for a program, or "Added".
  - A program's page (`ConnectorProgramPage`): "Run … on this Mac?", where it comes from with a link to its source,
    a warning that it runs with the person's access, the command line in monospace, the values it needs, when it runs
    and what removing leaves, Cancel and "Run on this Mac" (enabled once required values are filled).
  - When the build has a GitHub client ID, GitHub moves to "Connect in one click" and shows "Sign in with GitHub".
- **Slack setup page (`SlackSetupPage`):** the header shows "m of n done" or "All set", and
  each step has a numbered circle (clicking it turns the done mark on and off), a title, a one-line description, a
  console page button and copy buttons. Fields in the client step are checked as you type (a red reason line, or a green
  check when valid). A console step is done once its page has been opened or it has been marked by hand; saving the app
  marks every step done, and connecting an account completes the last step. Opened steps are kept in
  `YardletConnectorSetupOpened` (step names only).
  - Field checks: Google client ID `<digits>-<alphanumerics>.apps.googleusercontent.com` (entering the secret shows
    "That is the client secret"); the secret is at least 16 characters, has no spaces and is not a client ID; Slack
    client ID `digits.digits`; Slack secret (optional) is 32 hex digits.
- **What a setup page has added:** the Slack page's sign-in step, each product on the Zoom page, each App Store Connect
  key and each mail account have Disconnect (when the row's `…` menu has it) and Remove…, which asks first with the
  row's words (`ConnectorManageButtons`). On Windows the question stands under the row, as the page is a dialog itself
  (`ConnectorManageRow`).
- **The composer's "+" menu (`ComposerPlusMenu`, `ComposerMenuList`):** Add files or photos ("Add files" for a harness
  that cannot take images) · Add folder | Slash commands ▸ · Connectors ▸ (with the number that need reconnecting as a
  hint). A submenu opens in the same popover with a title and back, like "‹ Connectors". Keys: ↑↓ highlight, Return or
  Space choose, → open a list, ← back, Escape close (all at once). When the menu is opened from the keyboard, the first
  row is highlighted.
- **Connector list (`ComposerConnectorsMenu`):** Manage connectors, Add connectors | Yardlet connectors (switch rows
  first; a row that needs sign-in shows "Needs sign-in" and "Reconnect" or "Connect") | under the heading "The harness's
  own servers", the servers the harness loaded on its own (read-only, the state in one word). A server that a Yardlet
  connector stands in for shows "Uses Yardlet's connector" (gray, not counted among those to reconnect,
  `ComposerConnectorList.Row.State.yardletStandsIn`). Only when something is turned off in this task does a line say
  when a turned-off connector drops out. The connector card in the session rail on the right uses the same environment
  (`ComposerConnectorEnvironment`).
  - Per-task switch: turning a connector off is kept per task in `offInTasks` of `connectors.json` (also across Yardlet
    restarts), and removing the connector removes that choice too.
  - The rows for the harness's own servers are read-only, because turning one off would mean changing the harness's
    settings file (the "Harnesses' own servers" section).
  - Reconnect signs in from the start, but uses the previous sign-in until the new one is stored (the "Connection types"
    section). For entries that need a client or a token, clicking in the composer opens the settings.

- **Windows:** Settings › Connectors (`WinUI/ConnectorSettings.swift`) draws the same list, rows, state words, switch,
  action and `…` menu from `ConnectorSettingsProjection`, and the claude.ai account connectors switch. Its Add connector
  dialog (`WinUI/ConnectorAddDialog.swift`) has the search, "Connect in one click" (without the Mac's three data
  services and Xcode), "Paste a key or token", "Needs an OAuth app of your own" and "Another MCP server".
  Google, Microsoft 365, Slack, Zoom, App Store Connect and Mail (IMAP) open a page of their own in it, with "All
  services" and Escape to go back: the same steps, checks of what is typed, services per account and sign-in as the Mac's
  (`WinUI/AccountConnectorPages.swift`, `SignInAppConnectorPages.swift`, `AppStoreConnectPage.swift`,
  `MailConnectorPage.swift`, `ConnectorSetupParts.swift`, `ConnectorAccountList.swift`). A connector's "Set up…" and "accounts and services…" open
  that page too. Two questions the Mac asks in a sheet or a dialog are asked in the page, because Windows shows one dialog
  at a time: an account's OAuth client and its removal. The steps, their progress, the account rows' rules and what
  the pages do are shared (`Presentation/ConnectorSetupAssistant.swift`, `ConnectorSetupProgress`, `ServiceAccountRow`,
  `ConnectorSetupActions`). "You use these elsewhere" and "Set up in one go" are on the page (`WinUI/ConnectorOffers.swift`),
  "Agents on this PC" and "From MCP registries" in the dialog (`WinUI/ConnectorRegistryList.swift`: 30 rows at a time, more
  as the person scrolls, and the registry's next page at the end), and a program opens a page of its own there
  (`WinUI/ConnectorProgramPage.swift`), with the Mac's rules and texts (`ConnectorRegistryRules`, `ConnectorProgramWords`,
  `ConnectorSetupTile`). The composer's
  "+" has "Connectors" with Manage connectors, Add connectors, the per-task switches, Reconnect or Connect, and the
  harness's own servers, read-only (`WinUI/ComposerConnectorsFlyout.swift`, from `AppModel.composerConnectorList`).

What the person does (per service):

- Dynamic registration OAuth: Add connector → that service's "Connect" under "Connect in one click" (or "Connect in
  Yardlet" under "You use these elsewhere") → sign in and allow in the browser.
- No authentication: "Connect" in the same place. For Figma, first turn on the MCP server in the Figma desktop app → Dev
  Mode.
- Keys and tokens: "Connect" under "Paste a key or token" → create a token or key at the service and paste it.
- Google: the "Google" section; Apple (App Store Connect, the three Mac services, Xcode): the "Apple" section; Slack:
  the "Slack" section; GitHub: the "GitHub sign-in" section.
- After that, running Claude Code tasks see the tools from their next turn, and tasks in other harnesses when they next
  start or resume.

## 8. Storage

- `~/.yardlet/connectors.json`: name, slug, server address, auth type, state, the tool list and when it was read
  (`toolsUpdatedAt`), directory ID (`presetID`), your own OAuth client ID (`oauthClientID`, not a secret), scope, extra
  authorization parameters, the key's query name (`tokenQueryParameter`), server icons (`serverIcons`) and connectors
  turned off per task (`offInTasks`: task ID → connector ID), the header a pasted key goes in (`tokenHeader`), a
  sign-in page on another site the person agreed to (`approvedSignIn`: the server address and the page's host), and a
  program's runtime, program name, package, version, origin and environment names (`program`). Google and Microsoft
  services have `localService`, `account` (the address) and `googleAccountID` (the account's sign-in, for both), and the
  top of the file has the `googleOAuthClientID` of the Google app the user saved and the `microsoftOAuthApp` (client ID
  and directory) of the Microsoft app the user saved (neither is a secret). Apple services have `localService`, and App Store Connect also has `account` (the key ID). A Mail (IMAP) account has `localService`, `account` (the address) and `mailServer` (its IMAP and SMTP hosts, ports, TLS or STARTTLS, and user names). The server
  address of the three Mac services is the Mac app that holds that data (`/System/Applications/Calendar.app` and
  others), and Xcode's is the path of the `mcpbridge` it found. No secrets are written. Older files are read as they are
  (new fields are empty when missing).
- Keychain: generic password, service `<bundle ID>.connectors`, account the connector UUID (for Google, the ID of the
  account sign-in), and a JSON value (kinds `oauth`, `token`, `client`, `signingKey`, `password` and `program`; a
  Mail (IMAP) account's app password; a program's
  arguments and environment values; access and refresh tokens,
  expiry, client ID and secret, token endpoint and auth method, resource, and for Microsoft the scope a refresh names
  again (`refreshScope`); `signingKey` holds App Store Connect's key ID,
  issuer ID and PEM). `client` is what is left before sign-in or after a disconnect: only your own client. The ID and
  secret of the Google app the user saved are a single item under the same service with a fixed account
  (`GoogleOAuth.appCredentialID`). The Google app built into the build is not written to Keychain.
- Each item also records where its secret may be sent (`destination`, from `ConnectorRecord.credentialDestination`):
  the server's canonical address, a Mail (IMAP) account's IMAP and SMTP hosts and ports, a program's name or path, or
  `account:google` / `account:microsoft` for an account sign-in and the Google app the user saved. Every save sets it,
  and a connector uses only items recorded for its own destination (`ConnectorCredentialDestinationStore`); otherwise
  it has no credential and asks for a sign-in. An item without a destination is given its connector's the first time
  it is used, with no new sign-in. Adding a mail account again with other servers, pasting a new token, or signing in
  again saves the item for the connector's destination then.
- Ad-hoc builds also have an identifier-based designated requirement, so no keychain permission prompt appears after an
  update. QA bundles have a different bundle ID, so their items do not mix.
- Keychain calls run off the main thread, so the UI does not freeze while the keychain waits for a system prompt.
- On Windows the same JSON value is a file named by the connector UUID in `%LOCALAPPDATA%\Yardlet\connector-credentials`,
  sealed with DPAPI for the Windows user (`CryptProtectData` with `<bundle ID>.connectors` as its entropy,
  `WindowsConnectorCredentialStore`), because a Credential Manager item holds at most 2,560 bytes and a credential can be
  longer. A file that does not unseal is an error, not a missing credential. On both systems a credential that could
  not be read is read again at the next call or Connect, and the connector's row says so meanwhile. Unlike a Keychain
  item, which only Yardlet reads without asking, any program running as the same Windows user can unseal these files.
  Program connectors work in
  `%LOCALAPPDATA%\Yardlet\ConnectorPrograms\<connector ID>`.
- `connectors.json` holds every tool list and can run to a megabyte, so it is read and written off the main thread: read
  once at launch, then written after each change, in order, with changes made close together written once. The main
  window and the browser panel reach the connectors only after the launch read ends; a browser tab shown before then
  turns on password filling when it does. Quitting
  waits for the last write. A file that is there but cannot be read is left as it is, and Settings says that changes
  made there are lost when Yardlet quits. A write that fails is named at the bottom of the main window until a later
  one succeeds, and what it held is written with the next change.
- Disconnect deletes the token (and keeps your own client). Remove deletes the Keychain item. Yardlet does not ask the
  server to revoke tokens (RFC 7009). Permissions that macOS gave for the three Mac services stay after removal (the
  "Apple" section).
- The icon cache is in `~/Library/Caches/<bundle ID>/ConnectorIcons/` (the "Icons" section). Program connectors work in
  `~/Library/Caches/<bundle ID>/ConnectorPrograms/<connector ID>/`, which Remove deletes.

## 9. Google

### Google services and endpoints

| Connector | Tools | Where a call goes from your Mac |
|---|---:|---|
| Gmail | 30 | Gmail MCP (`gmailmcp`) |
| Google Calendar | 9 | Calendar MCP (`calendarmcp`) |
| Google Drive | 30 | Drive (15), Docs (2), Sheets (9) and Slides (4), through `drivemcp`, `docsmcp`, `sheetsmcp` and `slidesmcp` |
| Google Analytics | 6 | Local REST runner for the Analytics Admin and Data APIs |
| Google Ads | 3 | Local REST runner for the Google Ads API |

Each Workspace endpoint uses `https://<service>mcp.googleapis.com/mcp/v1`. Yardlet discovers tools with
`tools/list`, so the Workspace counts can change with Google's catalog. It sends each call to the endpoint
that lists the tool. Each authenticated POST carries the bearer token, `MCP-Protocol-Version`, `Mcp-Method` and
`Accept-Language`. A tool call also carries `Mcp-Name`.

### Reading mail attachments

Call `gmail_get_message`, `outlook_get_message` or `mail_get_message` with the account and message ID to list its
attachments. Repeat the call with the selected `attachmentId` to save the file. The result includes its absolute
`path`, safe `filename`, decoded byte `size` and `mimeType`. A task can open that path with its local file or PDF
reader. Each download uses a fresh task-specific directory in the host's temporary folder. The connector chooses
the destination, discards directory components in the file name, and limits each file to 25 MiB. Downloading uses
the same approval as reading the message. macOS empties the temporary folder by itself; on Windows Yardlet deletes, a
minute after its start and once a day, such a directory once nothing in it was read or changed for three days, unless
it holds anything besides the one file or a draft, an unsent message or a schedule names it (`WindowsLeftMailFiles`).

Gmail first reads the message through Google's Workspace MCP server. For attachments Google lists, Yardlet looks
up sizes and retrieves the selected MIME part through the Gmail REST API with the same account's agent grant.
The native Mailbox screen uses its own sign-in. On Outlook, a cloud reference attachment remains a link.
For a large IMAP message, the server lists the transfer-encoded size and the download reports the decoded size.

### Google app

In Settings › Connectors › Google, **Sign in to Google for Yardlet Calendar** uses Yardlet's built-in
OAuth app for the native Calendar screen. Its grant covers `calendar.calendarlist.readonly`,
`calendar.events`, `calendar.events.freebusy`, `openid` and `userinfo.email`.

Agent tools use your own OAuth client. Choose **Create a Personal Mode client** and open Google's one-page
setup with the account you want to connect. Name the client Yardlet so it is easy to find later. Google documents no
link parameter that fills in the name. Paste its client ID and secret into Yardlet, select the services
and choose **Sign in with Google**. Personal Mode authorizes only the account that creates the client. It
requires no app verification, shows no unverified-app warning and avoids the seven-day testing token expiry.
A Workspace organization can also use an Internal app. Under **Shared app for Workspace, Analytics, or Ads**, save your custom client. Use a dedicated desktop
client with **Use this client for an AI-powered agent** enabled for Workspace MCP calls.

### Accounts and services

Yardlet keeps the agent and native screen grants separately. Each service has its own per-task switch.
Accounts share the service's tool names. The `account` argument selects the address. Gmail tools request
`gmail.modify` and `gmail.settings.basic`. Calendar uses the three calendar scopes above. Drive requests
`drive`, `documents`, `spreadsheets` and `presentations` to read and edit files the account can access.
Analytics uses `analytics.readonly` and Ads uses `adwords` for reporting. Both request `userinfo.email` to identify the account.

### Tools

Google Analytics (`GoogleAnalyticsToolCatalog`, `GoogleAnalyticsToolRunner`, Analytics Admin and Data APIs v1beta). Names
and arguments follow Google's own Analytics MCP server (github.com/googleanalytics/google-analytics-mcp), whose
arguments are snake case:

| Tool | API | Notes |
|---|---|---|
| `get_account_summaries` | Admin `GET accountSummaries` | Every page, up to 2,000 accounts |
| `get_property_details` | Admin `GET properties/{id}` | `property_id` is `123` or `properties/123` |
| `list_google_ads_links` | Admin `GET properties/{id}/googleAdsLinks` | |
| `get_custom_dimensions_and_metrics` | Data `GET properties/{id}/metadata` | Only those with `customDefinition` |
| `run_report` | Data `POST properties/{id}:runReport` | `date_ranges`, `dimensions`, `metrics`, `dimension_filter` and `metric_filter` (FilterExpression as the API takes it), `order_bys`, `limit` (default 1,000), `offset`, `currency_code`. Rows come back as `headers` and lists of values |
| `run_realtime_report` | Data `POST properties/{id}:runRealtimeReport` | The same without dates |

Google Ads (`GoogleAdsToolCatalog`, `GoogleAdsToolRunner`, Google Ads API v26). Names follow Google's own Google Ads MCP
server (developers.google.com/google-ads/api/docs/developer-toolkit/mcp-server). The runner sends no developer token.

| Tool | API | Notes |
|---|---|---|
| `list_accessible_customers` | `GET customers:listAccessibleCustomers` | |
| `search` | `POST customers/{id}/googleAds:search` | `customer_id` (dashes dropped), `query` (refused without a request unless it starts with `SELECT`), `login_customer_id` as the `login-customer-id` header, `page_token` |
| `get_resource_metadata` | `POST googleAdsFields:search` | The fields under a resource name, with whether each can be selected, filtered and sorted |

- Analytics and Ads answers over 100,000 characters become an error that says how to narrow the request.

### Approval

The first read of each connector service asks once per task. A direct call that the harness already asks
about counts as that approval. For sensitive actions such as sending mail, editing a file or moving it to
trash, Google decides when to ask. Yardlet shows Google's Form Elicitation card in the conversation and
returns your choice. Depending on the action, Google may offer Allow once, Deny, or a 90-day permission
for a recipient, file, owner or tool. A task that runs without asking (Bypass permissions, Full access,
Antigravity bypass) answers Allow once automatically and never selects a 90-day permission. When Google
does not offer Allow once, an interactive bypass task falls back to the card so the person can decide;
a scheduled run or subagent in bypass mode cancels the call. In a task that asks the person the card is
shown as before; its scheduled runs and subagents have no interactive card, so the call is cancelled.

#### Prompt injection and external content

Mail, invitations and shared documents can contain instructions designed to mislead an agent. Yardlet
limits each task to its enabled connectors, blocks writes in Plan mode and checks the first read.
These controls and Google's approval cards limit what the agent can do. Read the action, recipients,
target file and duration on the card before approving. Yardlet keeps the content out of third-party
cloud scanning services to avoid sharing the original mail or document with another provider.

### Disconnecting

Disconnecting the agent grant clears its Keychain tokens. A separate Calendar or Mailbox sign-in can
still serve the native screen. Removing the whole Google account deletes its Keychain credentials.
When a mailbox or calendar account leaves its screen, Yardlet clears that account's in-memory data,
open window state, mailbox sync cursor (`Yardlet.mailboxCursors`) and calendar selections
(`Yardlet.calendarChoices`) as applicable. It removes delivered mail notifications for that account.
A separate Mail (IMAP) connection has its own credentials and removal. Quoted tool results stay in
the local task conversation and agent history until you delete that history. The agent provider's
own retention terms apply to results it receives.

## 10. Apple

Yardlet runs the connectors for App Store Connect, the Mac's calendars, reminders and contacts, and Xcode
inside the app (`appStoreConnect`, `appleCalendar`, `appleReminders`, `appleContacts` and `xcode` of
`LocalConnectorService`). Like Google, they go into the tasks of every harness and account through the one `yardlet` MCP
server, and the per-task switch and tool row labels work as for other connectors.

### Structure

| Connector | Directory sign-in type | What it calls | Tool names |
|---|---|---|---|
| App Store Connect | `appStoreConnectKey` (API key) | Apple's App Store Connect API (`https://api.appstoreconnect.apple.com/`, JSON:API) | `app_store_connect_*`; with two keys, the second key's are `app_store_connect2_*` |
| Apple Calendar | `macPermission` (macOS permission) | Calendars in EventKit (`EKEventStore`) | `apple_calendar_*` |
| Apple Reminders | `macPermission` | Reminders in EventKit | `apple_reminders_*` |
| Apple Contacts | `macPermission` | Contacts (`CNContactStore`) | `apple_contacts_*` |
| Xcode | `localApp` (an app on this Mac) | Xcode's MCP server (from Xcode 26.3), through the stdio bridge `mcpbridge` | `xcode_<Xcode's tool name>` (`xcode_BuildProject`) |

- The tools of App Store Connect and the three Mac services are built into the app, so no server is asked. Xcode's tools
  are the list the Xcode server gives as is, read when connecting and kept in `connectors.json`. Tool descriptions are
  under 260 characters.
- Icons: for the three Mac services and Xcode, the icon macOS gives that app (no network); for App Store Connect, the
  icon from Apple's developer site (the "Icons" section).

### App Store Connect

- Yardlet calls Apple's official API itself, with the person's API key. It does not go through another company's MCP
  server.
- **Key types** (Apple's "Creating API Keys for App Store Connect API"): only Account Holder and Admin can create team
  keys; a role is chosen at creation, and they reach all apps. Individual keys follow that user's permissions and cannot
  be used for certificates and profiles, sales and finance, or notarization (`notaryTool`). The `.p8` file can be
  downloaded only once.
- **Tokens** (Apple's "Generating Tokens for API Requests"): header `alg: ES256`, `kid` (key ID) and `typ: JWT`; payload
  `aud: appstoreconnect-v1`, `iat` and `exp`; `iss` (issuer ID) for a team key, and `sub: "user"` without `iss` for an
  individual key. Apple's lifetime limit is 20 minutes, so tokens are made for 15 minutes, and a new one is made 1
  minute before the old one ends. The signature is P-256's R‖S (64 bytes), made by
  `AppStoreConnectSigner` behind the contract `ES256Signing`, with CryptoKit on the Mac and swift-crypto on Windows. A build
  that cannot sign has no App Store Connect in the directory.
- **Refusal:** on a 401, the request is sent once more with a new token. Another 401 means the key was revoked or an ID
  is wrong, so the connector becomes "Needs sign-in", and the row's action is "Set up…", which opens the page to enter
  the key again.
- **Key storage:** the `.p8` file chosen on the page is read when "Connect" is pressed, checked to be a key, and kept in
  Keychain (`signingKey` in the "Storage" section). `connectors.json` has only the key ID. The key value is never in the
  UI, logs, the model or ordinary files. Reading the app list once (`GET /v1/apps?limit=1`) checks the key, and when
  that works, a line on the page asks whether to move that `.p8` file to the Trash (Move to Trash, Keep the File). No
  dialog is stacked over the sheet. The key ID is filled in from the file name (`AuthKey_<key ID>.p8`). Entering the
  same key ID again replaces that key.
- **14 tools** (9 read, 5 write; `AppStoreConnectToolCatalog`, `AppStoreConnectToolRunner`):

| Tool | API | Notes |
|---|---|---|
| `list_apps` | `GET /v1/apps` | Name, bundle ID, SKU, primary locale; filter by `bundleId` and `name` |
| `list_builds` | `GET /v1/builds?filter[app]` + `include=preReleaseVersion,buildBetaDetail` | Latest uploads first. `version` (marketing version), `buildNumber`, processing state, expiry, TestFlight internal and external state |
| `list_beta_groups` | `GET /v1/betaGroups?filter[app]` | Internal and external, public link |
| `list_beta_testers` | `GET /v1/betaTesters?filter[betaGroups]` or `filter[apps]` | Name, email, invitation type, state |
| `list_beta_feedback` | `GET /v1/apps/{id}/betaFeedbackScreenshotSubmissions` and `…CrashSubmissions` | Both merged, newest first: device, build, comment, screenshot addresses |
| `get_beta_crash_log` | `GET /v1/betaFeedbackCrashSubmissions/{id}/crashLog` | `logText` up to 100,000 characters |
| `list_customer_reviews` | `GET /v1/apps/{id}/customerReviews?include=response` | Filter by rating, territory and whether answered; sort by newest, oldest, highest or lowest |
| `list_app_store_versions` | `GET /v1/apps/{id}/appStoreVersions?include=build` | `appVersionState` (in review, rejected, ready for distribution…), release type, build |
| `list_review_submissions` | `GET /v1/reviewSubmissions?filter[app]` | Submission state and the versions in it |
| `add_beta_tester` | `POST /v1/betaTesters` (a new email; Apple sends an invitation email) or `POST /v1/betaGroups/{id}/relationships/betaTesters` | Asks first |
| `remove_beta_tester` | `DELETE /v1/betaGroups/{id}/relationships/betaTesters` | Asks first, destructive |
| `add_build_to_group` | `POST /v1/betaGroups/{id}/relationships/builds` | Asks first. External groups accept it after beta review approval |
| `reply_to_review` | `POST /v1/customerReviewResponses` | Asks first. Replaces an earlier reply if there is one |
| `submit_for_review` | Read the version → that app and platform's unsent submission (`READY_FOR_REVIEW`) or a new `POST /v1/reviewSubmissions` → `POST /v1/reviewSubmissionItems` → `PATCH …{submitted: true}` | Asks first. If a submission started in App Store Connect already holds that version (409), it is sent as is |

- Replies are flattened into resource IDs and attributes, and the next page is given as `nextCursor`, the `cursor` taken
  from Apple's `links.next`. Errors are Apple's `errors[].detail` and the HTTP status ("App Store Connect: There is no
  resource of type 'apps' with id '404' (HTTP 404)"), and IDs that cannot go into a path are refused before the request.
  Endpoints follow Apple's App Store Connect API OpenAPI spec (4.5.1).
- **Key roles** (Apple's "Role permissions", developer.apple.com/support/roles): submitting for review and distributing
  builds to external TestFlight groups work only for Account Holder, Admin and App Manager, and replying to reviews only
  for Account Holder, Admin and Customer Support. So the one role for which all five write tools work is Admin. With an
  App Manager key, only `reply_to_review` fails, with Apple's 403 text.

### The Mac's calendars, reminders and contacts

- iCloud offers no OAuth API for this data, so Yardlet uses what the Mac has synced (`MacDataStoring`,
  `MacEventKitStore`, `MacDataToolRunner`). The calendars are the iCloud and other accounts' calendars in the Calendar
  app. Calendars and reminders use EventKit (`requestFullAccessToEvents` and `requestFullAccessToReminders`, from macOS
  14), and contacts use Contacts.
- **Permission:** the three are turned on separately. When one is turned on (connected) and its permission is not
  decided yet, macOS asks once; if it is already allowed, macOS does not ask. If it was denied or a device policy blocks
  it, nothing is asked, and the reason shows: "macOS doesn't let Yardlet use Calendars. Turn Yardlet on in System
  Settings → Privacy & Security → Calendars, then try again." Tool calls only read the permission and never ask. If the
  permission is turned off later, calls return the same message.
- A build without usage descriptions in Info.plist (`swift run`) does not ask, because macOS ends an app that asks
  without one.
- **Tools:**
  - Apple Calendar: `list_calendars`, `list_events` (by default the next 7 days, all calendars or one, a word filter, up
    to 4 years), `search_events` (one year before and after), `get_event`, and `create_event`, `update_event` and
    `delete_event` (they ask first). Argument names are Google Calendar's (`summary`, `startTime`, `endTime`, `allDay`,
    `timeZone`, `calendarId`, `location`, `description`) plus `url`, `alertMinutes` and `span` (`thisEvent` or
    `futureEvents` for a recurring event). EventKit cannot invite attendees or answer invitations, so those arguments,
    `respond_to_event` and `suggest_time` are missing. One occurrence of a recurring event is named
    `<event ID>@<original start UTC>`. A time without an offset is read in the `timeZone` argument, or the Mac's time
    zone when there is none (`CalendarTime`).
  - Apple Reminders: `list_reminder_lists`, `list_reminders` (by default unfinished ones; by list, due range and words),
    `create_reminder` (a date only, or a date and time; priority none, low, medium or high = EventKit 0, 9, 5, 1),
    `complete_reminder` (undo with `completed: false`). The last two ask first.
  - Apple Contacts: `search_contacts` (name, email or phone number; with `@` it is an email, with 4 or more digits a
    phone number), `get_contact`. Read only. Contact notes are not read (that needs a separate entitlement).
- EventKit calls run off the main thread, and the store handles one at a time under a single lock. The EventKit and
  Contacts stores are made when a tool or the calendar first uses them, not when Yardlet starts, so nothing reaches
  the Mac's calendar or contacts service before then.
- The calendar (docs/CALENDAR.md) shows Apple Calendar's calendars through the same store
  (`MacCalendarTransport`) and never asks for permission; a Google or Outlook calendar the Mac also syncs is shown
  once, from its own connector (docs/CALENDAR.md, "One calendar reached two ways").
- **App bundle:** `NSCalendarsFullAccessUsageDescription`, `NSRemindersFullAccessUsageDescription` and
  `NSContactsUsageDescription` in Info.plist (English), and Korean in `ko.lproj/InfoPlist.strings`.
  `Packaging/Entitlements/Yardlet.entitlements` has the hardened runtime's
  `com.apple.security.personal-information.calendars` (reminders included) and
  `com.apple.security.personal-information.addressbook`. When a command that Yardlet started uses this data, macOS still
  asks in Yardlet's name. `DeveloperIDSigningTests` checks that each entitlement has usage descriptions in both
  languages.

### Xcode

- In Apple's MCP server (from Xcode 26.3), the stdio bridge `mcpbridge` connects to the tool service of a running Xcode.
  Yardlet starts `mcpbridge` as its own child process and exchanges JSON-RPC with it (`XcodeBridge`, `MCPStdioClient`).
  So Xcode asks Yardlet alone for access, not each harness.
- **Finding it (`XcodeBridge.locate`):** looks for `Contents/Developer/usr/bin/mcpbridge` in `DEVELOPER_DIR`, the folder
  that `/var/db/xcode_select_link` points to, then `/Applications/Xcode.app` and `Xcode-beta.app`, in that order. It
  only reads paths, because running `xcrun` or `xcode-select` on a Mac without the developer tools brings up an install
  prompt.
- **When the bridge starts:** only when the person clicks "Connect" (which reads the tool list) or "Reload tools", and
  when an Xcode tool is called. It does not start when the app or a task starts (the tool list is the one kept in
  `connectors.json`), and the list is not read again every 12 hours. This is so that these alone never launch Xcode.
  Once started, the bridge stays until Yardlet quits or the connector is removed, and if the bridge ends, the next call
  starts it once more. When Yardlet quits, standard input closes and the bridge ends too.
- **Client:** line-based JSON-RPC, replies matched by request ID for concurrent calls, the server's `ping` answered and
  other server requests refused, and `notifications/cancelled` for a cancelled call. Lines are split only on the newline
  byte (so U+2028 inside a JSON string does not split one). Builds and tests take minutes, so calls have no time limit
  of their own and follow the harness's tool time limit. The last line the bridge left on standard error as it ended
  becomes the error ("Xcode MCP access is disabled; turn it on in Xcode Settings > Intelligence > Model Context
  Protocol…", "No running Xcode found and could not launch one automatically.").
- **Conditions shown:** the Add connector tile says that a project must be open in Xcode, and the settings row shows the
  version and condition, as in "Xcode 27.1 · while it's open with a project". On failure, the reason shows with "Open
  Xcode with a project, and in Xcode Settings → Intelligence let other agents use Xcode's tools."
- **Import suggestion:** when harness settings have `xcrun mcpbridge`, Xcode appears in "You use these elsewhere"
  (`packages: ["mcpbridge"]`). A stdio Xcode server that a harness loads on its own has no address, so it is not subject
  to the stand-in and duplicate exclusion of the "Harnesses' own servers" section. So one task can get both the
  harness-side Xcode and the Yardlet-side Xcode.

### When the harness asks

- Tools that ask (`LocalConnectorService.approvalRequiredTools`): App Store Connect `add_beta_tester`,
  `remove_beta_tester`, `add_build_to_group`, `reply_to_review` and `submit_for_review`; Apple Calendar `create_event`,
  `update_event` and `delete_event`; Apple Reminders `create_reminder` and `complete_reminder`. Apple Contacts only
  reads. Xcode has no tools that Yardlet marks as asking.
- Claude Code: connector tools are not in the allow list, so the CLI asks on every call. The request
  cards for the writes above use Yardlet's text and have no "Always allow" (`AppleToolApproval`): inviting a tester
  (saying Apple sends an invitation email) and removing one, distributing a build (saying the group's testers can
  install it), replying to a review (saying it shows on the App Store and replaces an earlier reply, with the first
  1,200 characters of the reply), submitting for review, creating, changing and deleting events in this Mac's calendars,
  and adding, completing and un-completing reminders. Xcode tools get the CLI's usual card.
- Codex: follows the annotations. All writes have `readOnlyHint: false` and `openWorldHint: true` (because they sync to
  the account's server or become public), and deleting an event and removing a tester have `destructiveHint: true`.
  Xcode tools carry the annotations the Xcode server gave, as they are.
- ACP: that harness's MCP approval, as is.

### Turning off and removing

- Turn one off for a task with the per-task switch, and remove it with the settings row's `…` → Remove. Remove deletes
  the record and the Keychain item (the App Store Connect key) and ends Xcode's `mcpbridge`. Nothing is written to
  harness settings files.
- macOS permissions (Yardlet's entry under System Settings → Privacy & Security) stay after removal, like Google scopes.
  Yardlet does not take permissions back, so the person turns them off in System Settings (row `…` → "Open Privacy &
  Security…").

### What the person does

- **App Store Connect** (a team key; the Admin role is recommended):
  1. appstoreconnect.apple.com → Users and Access → Integrations → App Store Connect API → Team Keys → "Generate API
     Key" (or +). Only Account Holder and Admin see it.
  2. Name (for example "Yardlet"), and access **Admin** (App Manager if you do not need review replies). Generate.
  3. "Download API Key" in the new key's row (works only once) → `AuthKey_<key ID>.p8` appears in the Downloads folder.
     Copy the issuer ID above the key list.
  4. Yardlet Settings → Connectors → Add connector → App Store Connect "Set up…" under "Paste a key or token" → Team key
     → "Choose .p8 File…" (the key ID is filled in from the file name) → paste the issuer ID → "Connect" → choose
     whether to move the key file to the Trash.
  - For an individual key, instead of steps 1 and 2: in App Store Connect, your profile → Individual API Key → "Generate
    API Key" (without permission, an Admin has to grant the "Generate Individual API Keys" permission). In step 4,
    choose "Individual key" and leave the issuer ID out.
- **The Mac's calendars, reminders and contacts:** Add connector → Apple Calendar (or Apple Reminders, Apple Contacts)
  "Connect" under "Connect in one click" → "Allow" in the macOS dialog (once for each of the three). To turn one off
  later, turn Yardlet off in System Settings → Privacy & Security → Calendars (Reminders, Contacts).
- **Xcode:** in Xcode → Settings → Intelligence → Model Context Protocol, turn on letting outside agents use Xcode's
  tools. Open a project. Add connector → Xcode "Connect" under "Connect in one click" → allow it when Xcode asks about
  Yardlet's access.
- After that, Claude Code tasks see the tools from their next turn, and tasks in other harnesses when they next start or
  resume (the "Tool lists of running tasks" section).

### Not included

- App Store Connect: certificates, profiles, sales reports, notarization, editing metadata and screenshots, phased
  release, submitting for beta review and diagnostics other than crash logs.
- Mac: adding attachments, attendees or recurrence rules to events, editing and deleting reminders, writing contacts and
  reading their notes, and the data of the Notes and Messages apps.
- Xcode: the Yardlet side does not stand in for a stdio Xcode server that a harness loads on its own (see "Xcode"
  above).

## 11. Slack

The Slack MCP server (`https://mcp.slack.com/mcp`) has no dynamic registration and accepts only apps published in the
Slack Marketplace and internal apps of the workspace. So, unlike Google, no app can go into the build, and each
workspace makes one app from Yardlet's manifest.

- **Manifest (`SlackAppManifest`):** name "Yardlet", `oauth_config.redirect_urls` = `http://127.0.0.1:47823/callback`,
  `oauth_config.scopes.user` = the 30 user scopes the server lists (no bot scopes; a desktop redirect cannot take bot
  scopes), `oauth_config.pkce_enabled: true`, `settings.is_mcp_enabled: true`. Turning MCP on is part of the manifest,
  so there is no separate step for it.
- **Why PKCE is on:** Slack requires HTTPS redirects, and accepts a loopback http redirect only as the desktop redirect
  of an app with PKCE on. A PKCE app sends no secret in the token exchange, so the only value the person copies is the
  client ID. Once PKCE is on, Slack does not let it be turned off, and a PKCE app's refresh tokens expire after 30 days
  (refreshes keep it going while it is used; after more than 30 days without use, sign in again). For an existing app
  with PKCE off, a secret entered in the secret field (folded) is sent with `client_secret_post`.
- **Create link:** `https://api.slack.com/apps?new_app=1&manifest_json=<JSON>`. The JSON is compacted with sorted keys,
  and every character outside the RFC 3986 unreserved set is percent-encoded (`&`, `=`, `+`, `#`, `/`, `:`, quotes and
  parentheses).

What the person does:

1. Settings → Connectors → Slack under "Set up in one go" → **Create in Slack** (a Slack page with the manifest filled
   in) → choose the workspace → Next → create and install.
2. In the new app, Basic Information → App Credentials → copy the **Client ID** → paste it into Yardlet's field (the
   `digits.digits` format is checked).
3. **Sign in to Slack** → allow Yardlet in the browser (if the workspace requires admin approval, request approval).

## 12. GitHub sign-in

GitHub's remote MCP server (`https://api.githubcopilot.com/mcp/`) has no dynamic registration, so only hosts with a
registered OAuth app can offer a sign-in button. Yardlet signs in with the device flow of a GitHub OAuth app.

- **App:** the client ID of a GitHub OAuth app (Redirect URI `http://127.0.0.1/callback`, **Enable Device Flow** on) is
  in `YardletGitHubOAuthClientID` of `Packaging/Info.plist`. A client ID is a public value and the device flow needs no
  secret, so the build holds no secrets. To build with your own app, change this value. A Windows app has no Info.plist:
  `Windows/scripts/place-sign-ins.ps1` writes this ID, and Google's and Microsoft's when the build has them, into
  `YardletSignIns.json` beside the executable (`WindowsBuiltInSignIns`).
- **Flow (`GitHubDeviceSignIn`):** `POST github.com/login/device/code` (`client_id`, `scope=repo read:org workflow`,
  `Accept: application/json`) → the code (shaped like `WDJB-MJHT`) goes on the clipboard and shows in the connector row,
  and `github.com/login/device` opens in the default browser → `POST github.com/login/oauth/access_token`
  (`grant_type=urn:ietf:params:oauth:grant-type:device_code`) every `interval` seconds. `authorization_pending`
  continues, and `slow_down` changes the interval to the value GitHub gave. `access_denied` (cancel on GitHub's page)
  ends quietly, like Yardlet's cancel, and `expired_token` and `device_flow_disabled` end with a reason. When the code
  expires (15 minutes), Yardlet ends it on its side too.
- **Token:** OAuth app user tokens have no expiry and no refresh token, so only the access token is kept in Keychain. If
  the app is revoked on GitHub, the server refuses and the connector becomes "Needs sign-in".
- **When it is used:** for the GitHub entry, when the build has a client ID and there is neither a pasted token nor your
  own OAuth client (`signsInOnGitHub`). A connector already connected with a token stays as it is (to change it, remove
  it and add it again). While waiting, the row shows "Paste this code on GitHub's page: …" and a copy button.
- In a build without device code sign-in, put a personal access token into GitHub under "Paste a key or token", or after
  adding it, put a GitHub OAuth app (callback `http://127.0.0.1:47823/callback`) into the row's `…` → "Use an OAuth
  client of your own…".

## 13. Icons

- **Order (`ConnectorIconSources`):** the icons that connector's MCP server gave in `serverInfo.icons` of `initialize`
  (`https` on the same registrable domain as the server address, or `data:image/`; a light UI takes light → no theme →
  dark, a dark UI the reverse, and the largest in each theme) → the directory entry's `iconURL` (the service's own site)
  → the symbol or first letter. Other companies' favicon services and icons on sites other than the server's are not
  used. The app does not ship service logos.
- **Storing server icons:** when connecting and when a tool list older than 12 hours is read again, they go into
  `record.serverIcons`. A harness's own server may have no address, so its directory entry is found by name
  (`ConnectorPreset.preset(forServerNamed:)`) and that entry's icon is used.
- **Directory icons (`ConnectorPreset.iconAddresses`):** among each service homepage's
  `<link rel=icon|apple-touch-icon>` and the root's `apple-touch-icon.png` and `favicon.ico`, the ones on that service's
  domain and 32 px or larger. The company's static host that the homepage links directly, and the places the site
  redirects to, are followed as they are. Google services use Google's own images at
  `www.gstatic.com/images/branding/product/`, and App Store Connect uses the image on Apple's developer site
  (`developer.apple.com/assets/elements/icons/app-store-connect/`). Services without a usable icon (only 16 px, or only
  on another company's host) keep the symbol.
- **Apps on this Mac:** the directory icons of Apple Calendar, Apple Reminders, Apple Contacts and Xcode are those apps'
  `file://` addresses (`/System/Applications/Calendar.app` and others, `/Applications/Xcode.app`), and
  `ConnectorIconStore` draws the icon macOS gives that app (`NSWorkspace.icon(forFile:)`). It does not use the network,
  and without the app it is the symbol.
- **Fetching and cache (`ConnectorIconFiles`, `ConnectorIconLoader`):** an ephemeral `URLSession` without cookies, URL
  cache or credential storage fetches `https` only, within 15 seconds, up to 1 MB and only images that `NSImage` reads
  (PNG, ICO, SVG, JPEG). They are kept at `~/Library/Caches/<bundle ID>/ConnectorIcons/<FNV-1a 64>` and read from disk
  from the next launch. On failure, a marker is kept and the icon is not asked for again for a day. Clearing the cache fetches them
  again (nothing is written to the settings file). The app store in test processes does not use the network.
- **Drawing (`ConnectorIcon`):** at 20 pt or more, the image at 2/3 of the box's size in a pale box; in tool rows (16
  pt), the image only. Before fetching and on failure, the symbol or first letter.
- **Windows (`WinUI/ConnectorIcon.swift`):** the same sources, sizes and rules, kept at `%LOCALAPPDATA%\Yardlet\ConnectorIcons`,
  in Settings › Connectors, the Add connector dialog, the composer's "+", the session rail and tool rows. WinUI reads the
  first picture of an ICO, so the largest one is taken out first (`WindowsIconFile`), and a drawing (SVG) goes to
  `SvgImageSource`. Without a picture it is the first letter, since Windows has none of the Mac's symbols.

## 14. Security and limits

- Another process of the same user that gets a task token for `yardlet-mcp` can call connector tools too. This is the
  same boundary as for the browser tools ([AGENT_BROWSER_TOOLS](AGENT_BROWSER_TOOLS.md) section 6).
- Connector reads and writes follow the task permissions described under "Approval".
- Content read through a connector goes through that task's harness to its provider. The same goes for data from the
  Mac's calendars, reminders and contacts and from App Store Connect. Yardlet does not write the bodies, requests and
  responses it gets from services to the log.
- The App Store Connect API key is only in Keychain; Yardlet makes 15-minute tokens with it and sends them to Apple.
  What an agent can do with the key is set by the key's type and role (the "Apple" section).
- The Browserbase key goes in the request address, as Browserbase specifies (it may stay in server logs). It is not in
  Yardlet's files, UI or error text.
- Not supported: the old HTTP+SSE transport, Client ID Metadata Document (Yardlet has no https document
  address), resources and prompts (other than reading a tool's view, the "MCP Apps" section), requests the server sends inside a stream (elicitation, sampling, roots), showing
  progress notifications, blocking individual tools and `notifications/tools/list_changed` sent by connector servers
  (remote MCP) themselves (server lists are read again when connecting and every 12 hours).
- Program connectors run someone else's code with the person's access; macOS gives them no sandbox from Yardlet. The
  person sees the exact command before it runs and runs it with one button; Yardlet passes only a small environment,
  keeps values in Keychain, pins registry versions, refuses Docker mounts, devices, privileges and host networking, and
  runs nothing a registry or another app's settings say on their own (the "Programs on this Mac" section). A remote
  server is still the simpler choice where a service has one, and the list shows remotes first.
- Registry text is someone else's: it is shown as plain text and never reaches a model (the "Registries" section).
- The loopback listener, Keychain, opening the browser, SHA-256, EventKit
  and Contacts, and the addresses of the privacy panes in System Settings belong to the macOS platform layer. Windows
  has its own under the same contract (`WindowsConnectorCredentialStore`, `WindowsOAuthLoopback`), and no Mac data or
  Xcode connectors.

## 15. Code locations

| Location | Contents | Layer |
|---|---|---|
| `Sources/NativeHarnessClient/Connectors/ConnectorModels.swift` | Records, credentials (including the `client` and `signingKey` kinds), the store contract, naming rules (`ConnectorToolNaming`), services inside the app (`LocalConnectorService`: the Google and Apple services) | engine |
| `Sources/NativeHarnessClient/Connectors/ConnectorDirectory.swift` | The directory (`ConnectorPreset`), import suggestions, task state (`ConnectorTaskState`, `ConnectorTaskScope`), tool row labels | engine |
| `Sources/NativeHarnessClient/Connectors/NativeMCPConfigs.swift` | Reading harnesses' own settings (Claude `.claude.json` and `.mcp.json`, Codex `config.toml`, Antigravity `mcp_config.json`) and other apps' (`NativeMCPApp`: the Claude app, Cursor, VS Code), the servers a task loads on its own, one program's launch (`NativeMCPLaunch`) | engine |
| `Sources/NativeHarnessClient/Connectors/MCPRegistry.swift`, `MCPRegistryDirectory.swift` | Reading and checking registry answers (`MCPRegistryFormat`, `MCPRegistryCheck`), what connecting asks (`Reach`), order and merging, the registry client, what Add connector shows | engine |
| `Sources/NativeHarnessClient/Connectors/ConnectorLocalBridge.swift` | Agents on this Mac (Hermes Agent, OpenClaw): finding their program and the command their page shows | engine |
| `Sources/NativeHarnessClient/Connectors/ConnectorProgram.swift` | Program connectors: the record's `ConnectorProgram`, the Keychain `ConnectorProgramSpec`, registry packages as commands, finding the program, its environment, the page's draft (`ConnectorProgramDraft`) | engine |
| `Sources/NativeHarnessClient/Connectors/MCPHTTPClient.swift` | Streamable HTTP client, `WWW-Authenticate` parsing, event stream, key in the address | engine |
| `Sources/NativeHarnessClient/Connectors/ConnectorOAuth.swift` | Discovery, dynamic registration, your own client, authorization URL, token exchange and refresh, PKCE | engine |
| `Sources/NativeHarnessClient/Connectors/ConnectorCenter.swift` | The connector list, connecting and sign-in, the per-task switch, standing in for harness servers (`withYardletStandIns`), tool lists and calls, per-session token refresh (`ConnectorSession`), the Google app, accounts and sign-in, adding and connecting Apple services (`isAvailable`, `addLocal`, `addAppStoreConnectKey`), adding a Mail (IMAP) account (`addMailAccount`), list change notification (`onToolsChanged`) | engine |
| `Sources/NativeHarnessClient/Connectors/GoogleOAuth.swift` | Google endpoints, the app in the build (`BuiltInApp`), the Keychain item ID of the Google app, authorization parameters, scope checks | engine |
| `Sources/NativeHarnessClient/Connectors/OAuthAPISession.swift` | One account's bearer token for a REST API Yardlet calls itself (Google's, Microsoft Graph): refresh a minute before expiry and once after a 401, one at a time | engine |
| `Sources/NativeHarnessClient/Connectors/ConnectorToolSupport.swift` | Argument reading (`ConnectorToolArguments`) and schema pieces (`ConnectorToolSchema`) shared by Yardlet's own servers | engine |
| `Sources/NativeHarnessClient/Connectors/GoogleWorkspaceEndpoint.swift`, `GoogleWorkspaceMCPClient.swift`, `GoogleWorkspaceMCPBridge.swift`, `GoogleWorkspaceForm.swift`, `GoogleAccountCredentials.swift`, `GoogleWorkspaceMCPError.swift` | Workspace discovery, calls, tool arguments, approval cards, account grants and error messages | engine |
| `Sources/NativeHarnessClient/Connectors/GoogleAnalyticsToolCatalog.swift`, `GoogleAnalyticsToolRunner.swift`, `GoogleAdsToolCatalog.swift`, `GoogleAdsToolRunner.swift` | Analytics and Ads tools and scopes; Admin, Data and Google Ads API requests, report rows, the `SELECT` check | engine |
| `Sources/NativeHarnessClient/Connectors/MicrosoftOAuth.swift`, `GraphAPI.swift` | Microsoft's endpoints per tenant, the app in the build, the person's app, permissions and grant checks, sign-in errors; the Graph client (headers, page links only into Graph, uploads) and shared shapes (`GraphShape`) | engine |
| `Sources/NativeHarnessClient/Connectors/OutlookMailToolCatalog.swift`, `OutlookMailToolRunner.swift`, `OutlookCalendarToolCatalog.swift`, `OutlookCalendarToolRunner.swift`, `OutlookCalendarTransport.swift`, `OneDriveToolCatalog.swift`, `OneDriveToolRunner.swift`, `TeamsToolCatalog.swift`, `TeamsToolRunner.swift` | The Microsoft 365 tools, permissions and tools that ask; Graph requests and answers | engine |
| `Sources/NativeHarnessClient/Connectors/MailServerPreset.swift`, `MailAccountTools.swift`, `IMAPMailTransport.swift` | Mail (IMAP): the services' servers and steps, the five tools and the one that asks, and the account's IMAP connection the tools and the mailbox share | engine |
| `Sources/NativeHarnessClient/Connectors/AppStoreConnectAPI.swift`, `AppStoreConnectToolCatalog.swift`, `AppStoreConnectToolRunner.swift` | `.p8` keys and ES256 tokens (the `ES256Signing` contract and `AppStoreConnectSigner`), the key session (a new token after a 401), JSON:API requests, the 14 tools and those that ask | engine |
| `Sources/NativeHarnessClient/Connectors/MacDataStore.swift`, `MacDataToolCatalog.swift`, `MacDataToolRunner.swift`, `MacCalendarTransport.swift` | The Mac data store contract (`MacDataStoring`), permission states and error text; calendar, reminder and contact tools and running them; the Mac's calendars for the calendar | engine |
| `Sources/NativeHarnessClient/Connectors/MCPStdioClient.swift`, `XcodeBridge.swift` | stdio MCP client (matching request IDs, cancellation, the reason from standard error), the child process channel, finding `mcpbridge` and the Xcode version | engine |
| `Sources/NativeHarnessClient/Connectors/SlackAppManifest.swift` | The Slack app manifest and its create link | engine |
| `Sources/NativeHarnessClient/Connectors/GitHubDeviceSignIn.swift` | GitHub device code sign-in, the client ID in Info.plist | engine |
| `Sources/NativeHarnessClient/Connectors/ConnectorIcons.swift` | `MCPServerIcon` (`serverInfo.icons`), icon source order (`ConnectorIconSources`), own-site check (`ConnectorIconSite`), directory icon addresses | engine |
| `Sources/NativeHarnessClient/Connectors/MCPAppViews.swift`, `MCPAppBridge.swift`, `MCPAppPages.swift`, `ConnectorViewHost.swift` | MCP Apps: a tool's view and who may call it (`MCPAppTool`), the checked view (`MCPAppView`) and its policy (`MCPAppCSP`), the outer page and the view's own (`MCPAppPages`), the kept results (`ConnectorAppCalls`), a row's view (`ConversationConnectorView`), the JSON-RPC a view speaks (`MCPAppBridge`, `MCPAppHostContext`), one task's views (`ConnectorViewHost`) | engine |
| `Sources/NativeHarnessClient/AgentTools/AgentToolBroker.swift` | `tools/list` and the connector call path, per-task scope, injection conditions, `tools/watch` | engine |
| `Sources/NativeHarnessClient/AgentTools/LocalConnectorApproval.swift`, `MicrosoftToolApproval.swift`, `AppleToolApproval.swift`, `MailDraftApproval.swift` | Approval cards for local connector actions, including Microsoft and Apple tools and draft previews for Outlook and IMAP | engine |
| `Sources/NativeHarnessClient/AgentTools/AgentToolInjection.swift` | Injection documents, the `deniedMcpServers` setting, `ClaudeAIConnectorPreference` | engine |
| `Sources/YardletAgentTools/MCPServer.swift` | `listChanged: true`, the list the client got (`MCPToolListing`), watching the list and `notifications/tools/list_changed` (`watchToolList`) | engine |
| `Sources/NativeHarnessClient/Adapters/Claude/ClaudeProcessTransport.swift` | `ENABLE_CLAUDEAI_MCP_SERVERS=false` | engine |
| `Sources/NativeHarnessClient/Presentation/ConnectorSetupAssistant.swift` | "Set up in one go" step state, console links, values to copy, field checks | presentation |
| `Sources/NativeHarnessClient/Presentation/Connectors/` | What Settings › Connectors shows, for the Mac and Windows: a connector's state word and order (`ConnectorSettingsState`), its row's detail, action, sign-in step and `…` menu, whether a service is added, and the address check for adding by URL (`ConnectorSettingsProjection`), the Add connector directory's kinds, search and summaries (`ConnectorSetupGuide`), which setup steps were opened (`ConnectorSetupProgress`), an account's row (`ServiceAccountRow`), what the Slack, Zoom and App Store Connect pages do (`ConnectorSetupActions`), what a registry server asks and adding it (`ConnectorRegistryRules`), a program page's texts (`ConnectorProgramWords`), and the "Set up in one go" rows (`ConnectorSetupTile`) | engine |
| `Sources/NativeHarnessClient/Connectors/OAuthLoopbackRequest.swift` | What the loopback listener answers: the callback path, the redirect URI for a port, reading a request's head, the 404 and the "Connected to Yardlet" page | engine |
| `Sources/NativeHarnessClient/Platform/macOS/Connectors/` | Keychain store, loopback listener (Network.framework, fixed port choice), opening the browser, SHA-256, icons as `NSImage` (`ConnectorIconStore`, including those of apps on this Mac), the EventKit and Contacts implementation (`MacEventKitStore`; it does not ask without usage descriptions; addresses of the privacy panes in System Settings) | macOS |
| `Sources/NativeHarnessClient/Platform/Windows/WindowsConnectorCredentialStore.swift`, `WindowsOAuthUserAgent.swift` | DPAPI store, Winsock loopback listener, opening the browser, SHA-256 (swift-crypto) | Windows |
| `Sources/NativeHarnessClient/Views/AppShell/ConnectorSettingsView.swift` | Settings → Connectors, the one-word state (`ConnectorSettingsState`), the "Set up in one go" cards | views |
| `Sources/NativeHarnessClient/Views/AppShell/ConnectorAddSheet.swift` | The "Add connector" sheet, steps and links per service (`ConnectorSetupGuide`) | views |
| `Sources/NativeHarnessClient/Views/AppShell/ConnectorRegistryViews.swift` | "From MCP registries" (`ConnectorRegistrySection`) and a program's page (`ConnectorProgramPage`) | views |
| `Sources/NativeHarnessClient/Views/AppShell/GoogleSetupPage.swift`, `MicrosoftSetupPage.swift`, `SlackSetupPage.swift`, `ZoomSetupPage.swift`, `ServiceAccountList.swift`, `GoogleMailboxAppPasswordSheet.swift`, `ConnectorSetupAssistantViews.swift` | Google agent client setup and separate Calendar sign-in, a Google account's app password for Mail, Microsoft 365 and Zoom setup, the Slack setup steps, and the shared Google and Microsoft account list | views |
| `Sources/NativeHarnessClient/Views/AppShell/AppStoreConnectSetupPage.swift` | The App Store Connect page (steps, key type, choosing the `.p8`, ID fields, key list, the Trash question) | views |
| `Sources/NativeHarnessClient/Views/AppShell/MailAccountSetupPage.swift`, `WinUI/MailConnectorPage.swift` | The Mail (IMAP) page (the service from the address, its steps, the app password, other servers, the account list) | views, Windows |
| `Sources/NativeHarnessClient/Views/Composer/ComposerPlusMenu.swift` | Rows and keys of the composer "+" menu (`ComposerMenuList`), the "+" order (`ComposerPlusMenu`), the connector list (`ComposerConnectorsMenu`) | views |
| `Sources/NativeHarnessClient/Views/Conversation/Cards/ConnectorViewCard.swift`, `ConnectorViewWeb.swift`, `AppModel+ConnectorViews.swift` | A row's view (`ConnectorViewCard`), its web view, bridge script and policy (`MCPAppViewController`, `MCPAppSchemeHandler`), the views live at once (`MCPAppViewPool`), the request card for a view's write | views |
| `Sources/NativeHarnessClient/WinUI/EmbeddedPageBlock.swift`, `EmbeddedPage.swift`, `EmbeddedPageScript.swift` | The same on Windows: a row's view, its WebView2 page and the outer page's script (`EmbeddedPage`), the pages live at once (`EmbeddedPages`) | Windows |
| `Sources/NativeHarnessClient/Views/Composer/ComposerConnectorsMenu.swift`, `Presentation/Composer/ComposerConnectorList.swift` | The connector environment, `ConnectorIcon`, session rail rows, list state | views |

Tests:

| Location | Contents |
|---|---|
| `Tests/NativeHarnessClientTests/ConnectorTests.swift` | The whole flow with fake authorization and MCP servers, names, the broker, loopback, refresh (retrying temporary failures, refresh token rotation, refresh by another copy), a call's time limit and what goes again, Keychain (opt-in `NHC_KEYCHAIN_LIVE=1`) |
| `Tests/NativeHarnessClientTests/ConnectorDirectoryTests.swift` | The directory, discovery with real metadata shapes, your own client, public clients and the key in the address, the per-task switch, duplicate exclusion and standing in for Claude harness servers (`--settings`), settings parsing (fake values), import, the claude.ai environment, injection documents, tool rows |
| `Tests/NativeHarnessClientTests/ConnectorLiveToolsTests.swift` | `list_changed` and list refresh with a fake MCP client, `tools/watch` over the socket, per-task changes in a real `ConnectorCenter`, clients that re-read and clients that do not, notification at the end of a turn, per-harness text |
| `Tests/NativeHarnessClientTests/GmailConnectorTests.swift`, `GoogleCalendarDriveConnectorTests.swift`, `GoogleBuiltInAppTests.swift`, `GoogleAnalyticsAdsConnectorTests.swift` | With a fake Google (`FakeGoogle`, `FakeGoogleWorkspace`, `FakeAnalyticsAds`): sign-in, scopes, accounts, and the requests and asking for each tool; Calendar UI grants; Analytics reports and Ads reading only |
| `Tests/NativeHarnessClientTests/GoogleWorkspaceMCPClientTests.swift`, `GoogleWorkspaceMCPBridgeTests.swift`, `GoogleWorkspaceMCPApprovalRenderingTests.swift` | Workspace tool discovery and pagination, attachments and file IDs, and Google approval choices in the conversation, notifications and remote views |
| `Tests/NativeHarnessClientTests/MicrosoftConnectorTests.swift` | With a fake identity platform and Graph (`FakeMicrosoft`): the public-client sign-in, a tenant of the person's app, rotated refresh tokens, the requests of mail, calendar, OneDrive and Teams tools, and a request card |
| `Tests/NativeHarnessClientTests/AppleConnectorTests.swift` | The whole flow with a fake App Store Connect (checking the token signature on every request), a fake Mac store and a fake `mcpbridge`: team key and individual key tokens, the key only in Keychain, the request and reply for each tool, refused keys, asking only for writes and the card text, Mac permissions and calendars, reminders and contacts, finding, connecting, restarting and removing Xcode, stdio with a real shell process |
| `Tests/NativeHarnessClientTests/GitHubDeviceSignInTests.swift` | Device code request, waiting, refusal and expiry, sending it to MCP as a bearer token |
| `Tests/NativeHarnessClientTests/MCPRegistryTests.swift` | Recorded registry answers (`Fixtures/mcp-registry-*.json`), checks on someone else's data, order, the client's requests, commands from packages, program connectors with a fake stdio server (keys only in Keychain, a harness's own copy, removal), a key in a named header, other apps' settings and one program's launch, agents on this Mac found with fake programs |
| `Tests/NativeHarnessClientTests/ConnectorRegistryRenderingTests.swift` | Draws the registry list, a search, a program's page and programs offered from other apps under `.build/connector-registry-qa/`, light and dark |
| `Tests/NativeHarnessClientTests/ConnectorSetupAssistantTests.swift` | The Slack manifest and link encoding, Google and Slack step state, field checks, suggestions read by name only |
| `Tests/NativeHarnessClientTests/MCPAppConnectorTests.swift`, `MCPAppViewRenderingTests.swift` | MCP Apps with a fake server (`FakeAppServer`): view-only tools, reading and checking a view, kept results per harness's row, a view's calls and the question before a write, the policy's sources, the bridge's order; a view drawn by the real web view in its row (isolation probes, height, both appearances, `.build/mcp-apps-qa/`), and a long conversation |
| `Tests/NativeHarnessClientTests/ConnectorIconTests.swift` | Icon order, themes and source limits, fetching, cache and waiting after a failure (opt-in `YARDLET_CONNECTOR_ICONS_LIVE=1` fetches from the real service sites and draws them) |
| `Tests/NativeHarnessClientTests/ConnectorsRenderingTests.swift`, `ConnectorsEasyQARenderingTests.swift`, `PlusConnectorsQARenderingTests.swift`, `GmailSetupRenderingTests.swift`, `AppleConnectorsRenderingTests.swift`, `MicrosoftZoomRenderingTests.swift` | Draws settings, the add sheet, the assistants, the composer list and the App Store Connect page under `.build/`, in light and dark. The Apple connection flow runs with accessibility presses in a transparent off-screen window |

## 16. QA (without a model turn)

`scripts/connector-qa/`:

- `mock-connector-server.py`: an authorization server + MCP server on 127.0.0.1. It checks the registered redirect URI,
  PKCE verification, resource, bearer token and MCP session like a real server, and approves authorization at once and
  redirects back. It answers `tools/call` with an event stream that starts with a progress notification.
- `run-check.sh <QA app> <output folder>`: starts the mock server, launches the QA bundle with a temporary home and the
  settings fixture (`connectors`), and has it add and connect a connector through `YARDLET_CONNECTOR_QA_ADD`.
  `YARDLET_CONNECTOR_QA_FOLLOW_SIGN_IN=1` makes URLSession follow the authorization URL's redirects instead of a
  browser, and `YARDLET_CONNECTOR_QA_MEMORY_CREDENTIALS=1` keeps credentials in memory in a temporary home without a
  login keychain. Then `drive-mcp.py` starts `yardlet-mcp` like a harness and checks the list and calls.
  `run-check.sh finish …` quits the app, launches it again with `YARDLET_CONNECTOR_QA_REMOVE_ALL=1` to remove the
  connectors, and then stops the server.
- `mcp-apps-server.py`: a server without sign-in whose tools name MCP App views, and the views (the "MCP Apps"
  section): a profile card that reports its height at once and, with `--github-views <folder>`, GitHub's own profile
  and new pull request views as its MCP server release ships them (kept outside the repository). A QA bundle launched
  with `qa-launch.sh` adds it as "QA Apps" (`YARDLET_CONNECTOR_QA_ADD`) in a temporary home, and a second launch with
  `--ui-fixture=connector-views` (`ConnectorViewsFixture`; `--ui-fixture-connector-views=github|pull-request|long`)
  opens a task whose conversation called those tools, so the views are drawn in the app's own window. The window of a
  QA bundle is clear and off every screen, so a capture of the display shows nothing of it:
  `--ui-fixture-connector-views-report=<folder>` writes each view's state and height (`views.log`), the window as the
  app draws it (`window.png`) and each view whole (`view-N.png`).
- A debug build of the Windows app reads the same `YARDLET_CONNECTOR_QA_ADD`, `YARDLET_CONNECTOR_QA_FOLLOW_SIGN_IN`,
  `YARDLET_CONNECTOR_QA_MEMORY_CREDENTIALS` and `YARDLET_CONNECTOR_QA_REMOVE_ALL` (`ConnectorCenter+QA.swift`), so the
  mock server, run where Windows can reach it on `127.0.0.1`, checks its sign-in and calls the same way.
  `YARDLET_CONNECTOR_QA_LIST=<file>` keeps the connector list in that file there, since a temporary home does not move
  `~/.yardlet` on Windows.
- `drive-codex.py`: puts the server into the Codex app-server of an empty temporary `CODEX_HOME` through the `config` of
  an ephemeral `thread/start`, and sends `mcpServerStatus/list` and `mcpServer/tool/call`.

Real service sign-ins and model turns are not part of this QA. Unit tests use fake authorization, MCP and Google servers
and real metadata shapes, and rendering tests draw without a screen.

## 17. Microsoft 365

Outlook Mail, Outlook Calendar, OneDrive and Microsoft Teams are servers that Yardlet runs inside the app on Microsoft
Graph v1.0 (`outlookMail`, `outlookCalendar`, `oneDrive` and `teams` of `LocalConnectorService`, `accountProvider`
`.microsoft`). Like Google's, they go into the tasks of every harness and account through the one `yardlet` MCP server,
tokens stay in Yardlet, and the per-task switch and tool row labels work as for other
connectors. Each Microsoft account signs in once for the services turned on for it, with the same account machinery as
Google's (the "Google" section, "Accounts and services").

### App and sign-in

- **The app** is a public client of the Microsoft identity platform: authorization code with PKCE `S256`, no secret, and
  the fixed loopback `http://127.0.0.1:47823/callback`. A build may carry Yardlet's own registration:
  `scripts/build-app.sh` reads `YARDLET_MICROSOFT_CLIENT_ID` or `Packaging/MicrosoftOAuthClient.json`
  (`{"client_id": …}`, kept out of git; an example is `Packaging/MicrosoftOAuthClient.example.json`) and writes
  `YardletMicrosoftOAuthClientID` into Info.plist (`MicrosoftOAuth.BuiltInApp`). A person may save an app of their own
  (client ID and an optional directory), which takes precedence; it is kept in `connectors.json` because a public client
  has no secret. Each account's Keychain item carries the client and token endpoint it signed in with.
- **Endpoints:** `https://login.microsoftonline.com/{tenant}/oauth2/v2.0/authorize` and `…/token`, where the tenant is
  `common` (work, school and personal accounts) unless the person's app names its directory; Graph at
  `https://graph.microsoft.com/v1.0/`. No discovery request and no dynamic registration.
- **One sign-in** asks for `offline_access`, `User.Read` and the permissions of the services turned on, in directory
  order, with `prompt=select_account` for a new account and `login_hint=<address>` for a sign-in again. A missing refresh
  token is a failure. The identity platform rotates refresh tokens on every use; the new one replaces the stored one,
  and each refresh names the permissions again (`ConnectorCredential.refreshScope`).
- **Granted permissions:** the token answer lists Graph permissions with or without `https://graph.microsoft.com/`, in
  any case; both are read (`MicrosoftOAuth.grantedServices`). A service whose permissions are missing gets "Needs
  sign-in" with a reason, as Google's partial grants do.
- **Account address:** Graph `GET me?$select=mail,userPrincipalName`: `mail`, else the sign-in name (a personal account
  may have no `mail`). A different account on a reconnect, cancelling, merging the same account, and names (`outlook_…`,
  `outlook_calendar_…`, `onedrive_…`, `teams_…`, which every account shares with `account`) are as for Google.
- **Consent:** none of the permissions needs an administrator by Graph's permission table, but an organization's
  consent policy can still require one; Microsoft's default for a new tenant leaves mail, calendar and chat permissions
  out of user consent. The page says to ask the administrator to grant consent, or to register the app in the
  organization. Personal accounts have Outlook and OneDrive; Graph has no Teams for them, so a new account starts without
  Teams.

### Permissions

| Service | Permissions | Why |
|---|---|---|
| All | `offline_access`, `User.Read` | Stay signed in; read whose account it is |
| Outlook Mail | `Mail.ReadWrite`, `Mail.Send` | Search and read, drafts, read state, flags, categories and moving; sending |
| Outlook Calendar | `Calendars.ReadWrite` | Read, create, change, delete and answer events; free and busy times |
| OneDrive | `Files.ReadWrite` | Read every file; create new files and folders (see below) |
| Microsoft Teams | `Chat.Read`, `ChatMessage.Send`, `Team.ReadBasic.All`, `Channel.ReadBasic.All`, `ChannelMessage.Send` | Read chats; send to chats and channels; list teams and channels |

- Graph has no OneDrive permission that writes only new files without a file picker, so the code keeps the writes to
  new files and folders: an upload's `@microsoft.graph.conflictBehavior` is `fail` (default) or `rename`, never
  `replace` (Graph's default for a PUT), and there is no delete, move or sharing.
- Reading channel messages needs `ChannelMessage.Read.All`, which only an administrator can grant, so it is left out.

### Tools

Names and arguments follow Yardlet's Gmail, Google Calendar and Google Drive tools where they mean the same, so a model
uses both providers alike. Graph's list answers become `nextPageToken`, which is the page link Graph gave; a link that
does not point into the Graph base is refused before any request, so the token goes nowhere else. Errors show Graph's
`error.message` and the HTTP status.

Outlook Mail (`OutlookMailToolCatalog`, `OutlookMailToolRunner`):

| Tool | Graph | Notes |
|---|---|---|
| `search_messages` | `GET me/messages` or `me/mailFolders/{id}/messages` | `query` as `$search` (KQL; Graph sorts by date and takes no `$orderby` with it), otherwise newest first; `folderId` (an ID or `inbox`, `archive`…), `unreadOnly`, 1–50 per page. No body |
| `get_message` | `GET me/messages/{id}` with attachment metadata, or `GET …/attachments/{id}/$value` for a selected attachment | `format` text (default, `Prefer: outlook.body-content-type="text"`) or html, 40,000 characters |
| `list_folders` | `GET me/mailFolders` or `…/childFolders` | |
| `create_draft` | `POST me/messages`, or `createReply`/`createReplyAll`; then each file by `POST …/attachments`, or from 3 MB through `POST …/attachments/createUploadSession` | to, cc, bcc, subject, body or htmlBody, `replyToMessageId`, `replyAll`, `attachments` |
| `send_draft` | `POST me/messages/{id}/send` | |
| `send_message` | `POST me/sendMail` (kept in Sent Items), or `reply`/`replyAll`; with attachments, a draft as for `create_draft`, then `POST …/send` | A reply's text goes as `comment`, which keeps the quoted original. A draft whose files could not all be added is deleted |
| `update_message` | `PATCH me/messages/{id}`, `POST …/move` | `isRead`, `flag`, `categories`, `moveToFolderId`; moving gives a new ID |

Addresses with a comma, a line break or no `@` are refused before the request. Attachments follow Gmail's rules
(`GmailAttachmentFiles`, above) and are checked before any request. Graph takes a file under 3 MB in one request
(`OutlookMailTransport.attachmentLimit`); a larger one goes through an upload session, its bytes sent in order in ranges
of 3,200 KiB (`OutlookMailTransport.uploadRange`, under the 4 MB Graph asks for) to the session's own address, which
carries its own authorization, so the account's token is not sent there. An upload that fails is cancelled. The
result lists each attached file's name and size.

Outlook Calendar (`OutlookCalendarToolCatalog`, `OutlookCalendarToolRunner`):

| Tool | Graph | Notes |
|---|---|---|
| `list_calendars` | `GET me/calendars` | |
| `list_events` | `GET me/calendarView` or `me/calendars/{id}/calendarView` | By default the next 7 days, in start order, recurring events expanded |
| `get_event` | `GET me/events/{id}` | With the body as text |
| `suggest_time` | `POST me/calendar/getSchedule` | Everything but free counts as busy, then `CalendarTime.freeSlots` as for Google. A personal account has no `getSchedule`: its own events stand for its busy times, and the attendees come back in `unavailableCalendars` |
| `create_event` | `POST me/events` or `me/calendars/{id}/events` | `summary`, `startTime`, `endTime`, `timeZone`, `allDay`, `description`, `location`, `attendeeEmails`, `optionalAttendeeEmails`, `addTeamsMeeting`, `reminderMinutes`, `showAs`. Outlook invites the attendees |
| `update_event` | `PATCH me/events/{id}` (with a GET first when times or attendees change) | Moving only the start keeps the length; `addedAttendeeEmails`, `removedAttendeeEmails` |
| `delete_event` | `DELETE me/events/{id}` | For a meeting the account organizes, Outlook sends a cancellation |
| `respond_to_event` | `POST me/events/{id}/accept`, `decline` or `tentativelyAccept` | `responseStatus`, `responseComment`, `sendResponse` |

- Times: Graph is asked for and given times in UTC (`Prefer: outlook.timezone="UTC"`, `{dateTime, timeZone: "UTC"}`), so
  no Windows time zone name is needed. A time without an offset is read in `timeZone` or this Mac's zone, and answers
  give each time with that zone's offset. An all-day event is midnight UTC of its first day and of the day after its last,
  which Outlook keeps on those dates; answers give its first and last day.

OneDrive (`OneDriveToolCatalog`, `OneDriveToolRunner`):

| Tool | Graph | Notes |
|---|---|---|
| `search_files` | `GET me/drive/root/search(q='…')` | Names, metadata and content, including files shared with the account |
| `list_folder` | `GET me/drive/root/children` or `me/drive/items/{id}/children` | |
| `get_file_metadata` | `GET me/drive/items/{id}` | Name, type, size, folder, link, last change |
| `read_file_content` | The item's `@microsoft.graph.downloadUrl` | Text files only (text types and common text extensions), 100,000 characters |
| `download_file_content` | The same address | base64, up to 5 MB |
| `upload_file` | `PUT me/drive/items/{parent}:/{name}:/content?@microsoft.graph.conflictBehavior=fail` | Text or base64, up to 4 MB; `rename` on request; names with `/ \ : * ? " < > |` are refused |
| `create_folder` | `POST me/drive/items/{parent}/children` | `fail` or `rename` |

- The download address is short-lived and carries its own authorization, so it is fetched without the account's token.
  `me/drive/recent` is not used: Microsoft stops it in November 2026.

Microsoft Teams (`TeamsToolCatalog`, `TeamsToolRunner`):

| Tool | Graph | Notes |
|---|---|---|
| `list_chats` | `GET me/chats?$expand=members` | Most recently active first within the page, with members' names |
| `list_chat_messages` | `GET chats/{id}/messages` | Newest first, HTML read as text, 8,000 characters each |
| `send_chat_message` | `POST chats/{id}/messages` | Text |
| `list_teams` | `GET me/joinedTeams` | |
| `list_channels` | `GET teams/{id}/channels` | |
| `send_channel_message` | `POST teams/{id}/channels/{id}/messages` or `…/messages/{id}/replies` | `subject` for a new post, `replyToMessageId` for a thread |

### When the harness asks

- Tools that ask (`LocalConnectorService.approvalRequiredTools`): Outlook Mail `send_draft`, `send_message` and
  `update_message`; Outlook Calendar `create_event`, `update_event`, `delete_event` and `respond_to_event`; OneDrive
  `upload_file` and `create_folder`; Teams `send_chat_message` and `send_channel_message`. Drafts are not asked about.
- Claude Code: the request cards use Yardlet's text and have no "Always allow" (`MicrosoftToolApproval`): mail shows the
  recipients, subject and the first 1,200 characters of the body; a message change shows read state, flag, categories and
  where it moves; events show the title, time, invitees, a Teams link and what Outlook sends; OneDrive shows the name,
  folder and what happens when the name is taken; Teams shows the chat or the team and channel, and the message.
- Codex and ACP: from the annotations (`destructiveHint` on `update_message`, `update_event` and
  `delete_event`).

- The mailbox (docs/MAILBOX.md) shows the inbox of each connected Outlook Mail account with the same sign-in
  and session, and asks for no other permission.
- The calendar (docs/CALENDAR.md) shows each connected Outlook Calendar account's calendars and answers its
  invitations with the same sign-in, session and requests as the Outlook Calendar tools (`OutlookCalendarAPI`), and
  asks for no other permission.

### Turning off and removing

- Per task with the switch; per account with the service chips on the Microsoft page; Remove deletes the record, and the
  account's Keychain item goes with its last service. Yardlet does not revoke consent at Microsoft: a personal account
  removes Yardlet at account.live.com/consent/Manage, and an organization's administrator removes its consent in
  Microsoft Entra.

### Your own Microsoft app

Someone whose build has no Microsoft app, or whose organization admits only apps it registered, registers one in
Microsoft Entra. The Microsoft page opens the steps in order (`ConnectorSetupAssistant.microsoft`):

1. **App registrations → New registration** (entra.microsoft.com): name Yardlet; supported accounts "any organizational
   directory and personal Microsoft accounts", or only the organization's; no redirect yet.
2. **Manifest**: add `http://127.0.0.1:47823/callback` to `publicClient` → `redirectUris`, or in the older AAD Graph
   manifest `{ "url": "http://127.0.0.1:47823/callback", "type": "InstalledClient" }` to `replyUrlsWithType`, and save.
   **Authentication → Add a platform → Mobile and desktop applications** (the "Public client/native" platform) takes
   the same address as a custom redirect URI. A public client redirect makes the app a desktop client with no secret
   (learn.microsoft.com/entra/identity-platform/reply-url). Not as a web or single-page redirect: those need a secret
   or an `Origin` header.
3. **API permissions → Microsoft Graph → Delegated**: the permissions above. An administrator may grant consent for the
   organization here.
4. Paste the **Application (client) ID**, and for a single-organization app its **Directory (tenant) ID**, then Save.
   A school or work account that cannot open the admin center's app list finds the client ID as the app's `appId` in
   Graph Explorer (developer.microsoft.com/graph/graph-explorer):
   `GET https://graph.microsoft.com/v1.0/me/ownedObjects`.
5. Pick the services and **Sign in with Microsoft**.

### Not included

- Mail: deleting, rules, shared mailboxes, downloading cloud reference attachments.
- Calendar: recurrence rules on create, shared calendars of other people, rooms.
- OneDrive: replacing or deleting files, sharing, SharePoint sites, reading Word, Excel, PowerPoint and PDF as text.
- Teams: reading channel messages (administrator consent), creating chats or teams, meeting transcripts.

## 18. Mail over IMAP

Gmail addresses at `gmail.com` and `googlemail.com` can connect directly with a Google App Password through
`imap.gmail.com` and `smtp.gmail.com` for the Mailbox and the basic `mail_*` tools. A Google account already
signed in for Gmail's agent tools, at any domain, connects the same way from its row's **Show in Mail**
(`GoogleMailboxAppPasswordSheet`), which takes Gmail's servers without matching the domain. Outlook.com, Hotmail,
Live and MSN addresses use the Microsoft 365 connector. Each Mail (IMAP) connector serves one address. How it is added,
read and sent, and its servers per service, are in docs/MAILBOX.md ("Mail accounts over IMAP"); this section covers
what belongs to connectors.

- **Adding.** Add connector › Mail (IMAP) › Set up… opens the setup page (`MailAccountSetupPage`, on Windows
  `MailConnectorPage`; what is typed and what it means is `MailAccountDraft` in both): the address picks
  the service and its steps, the app password goes in a secure field, and Connect signs in to IMAP and SMTP once
  (`ConnectorCenter.addMailAccount`). Nothing is stored until both servers accept it. The same address added again
  replaces its password and servers. Every account shares the `mail_…` tools, each call naming its address in
  `account`; a later account's own slug (`mail_dana`, the part before the `@`) names only its tools from before.
- **Tools** (`MailAccountToolCatalog`): `search_messages` (a folder's newest messages, or the server's search of
  that folder; with no folder, the inbox's newest messages or a search of the inbox, the archive and sent mail),
  `get_message`, `list_folders`, `create_draft` (a new message, or a reply with the original's subject and quote, with
  `attachments` by Gmail's rules, `GmailAttachmentFiles`) and `send_draft`. Names and arguments follow Outlook Mail's.
  `get_message` also saves a selected attachment (see [Reading mail attachments](#reading-mail-attachments)). Reading preserves its flags.
- **When the harness asks.** `send_draft` asks the person before every call, with the account named and the draft read
  back from the server: its recipients, subject, files and body, or its ID when it could not be read.
- **Connecting** signs in to the IMAP server; a refused password marks the connector as needing the account again,
  from the mailbox, a tool call or a reconnect alike. Its row then offers **Set up…**, which opens the page to enter
  the address and a new app password, and the row's menu has **Mail accounts…** at any time.
- **Turning off and removing.** Remove deletes the record and the Keychain item and closes the connection. The app
  password stays valid at the service until the person deletes it there.

## 19. MCP Apps

A connector's tool may name an HTML view for its results (MCP Apps, extension `io.modelcontextprotocol/ui`): `_meta.ui.resourceUri`, a `ui://` resource. Yardlet draws it in the conversation under the call, the same
way in every harness, for connectors it reaches as an MCP client (remote servers and programs; Yardlet's own Google,
Microsoft and Apple servers name no views). Servers a harness loads itself, and a harness's own MCP Apps support, are
not part of this. The design record is [MCP_APPS_CONNECTORS](design/MCP_APPS_CONNECTORS.md).

- **Saying so.** Yardlet's `initialize` does not name the extension, so every tool runs as it did before Yardlet drew
  views: GitHub's `create_pull_request`, `update_pull_request` and `issue_write` make the change, and their views show
  what was made. GitHub, and any server that keeps view data for a client that does not say either way, still lists
  its views. A server that leaves them out for such a client shows text.
- **Who may call what** (`MCPAppTool`). `_meta.ui.visibility` defaults to both. A tool without `"model"` is not in any
  harness's list, and a model's call to its name answers as no tool's. A view may call only tools with `"app"` of the
  connector that served it. `_meta.ui` is taken off the copy a harness gets, because the Yardlet MCP server serves no
  resources.
- **Reading the view** (`ConnectorCenter.appView`). `resources/read` through the connector's session (sign-in renewal
  included) or its program, within 30 seconds. Only a `ui://` URI the tool names; a `text/html` content item (with or
  without `;profile=mcp-app`) in `text` or base64 `blob`, at most 5 MB. Its `_meta.ui` gives the origins it may use
  (`csp`) and `prefersBorder`. The last eight views read are kept in memory for the app's run.
- **The result a view shows.** A model's call to a tool with a view keeps its whole result in memory
  (`ConnectorAppCalls`: `content`, `structuredContent`, `isError`; not the result's `_meta`), under the task, Yardlet's
  tool name and the arguments as sorted JSON: 20 per task, 200 in all, none over 1 MB. A row finds it by the tool name
  its harness wrote (Claude Code `mcp__yardlet__<name>`, Codex `yardlet` and `<name>`, Antigravity
  `mcp_yardlet_<name>` or `mcp_yardlet_<8 hex>_<name>`, in the call's kind or title) and the arguments it shows; two
  calls with the same arguments show the newer result. A row with none kept (a conversation from before Yardlet
  started) shows its view only for a read-only tool, from what its harness kept: Codex's result, or the row's text. A
  tool that changes something stays text then, since GitHub's write views draw their form for a result they cannot
  read as finished.
- **In the conversation.** A completed call whose tool has a view is a tool row whose detail is the view, open unless
  the person folds it. A conversation drawn before the connectors' tools were read (at launch) or before the connector
  was connected reads its rows again when they change (`ConnectorToolLabels.generation`), and a row that turns out to
  have a view opens on it. It joins no group of calls, and a folded turn keeps it in view. A running or failed call is an
  ordinary row. The view is as tall as it reports (`ui/notifications/size-changed`), up to 600 points, then scrolls
  inside; scrolling over a view that fits scrolls the conversation. `prefersBorder` true or absent draws a hairline
  frame. The phone remote shows the row's text.
- **Hosting** (`MCPAppViewController`). One `WKWebView` per drawn view, in its own non-persistent data store, so it
  shares no cookies or storage with the browser, other views or tasks, and Yardlet's files are not reachable. Two
  documents come from Yardlet's scheme `yardlet-mcp-view` at two random hosts, so two origins: the outer page holds
  only `<iframe sandbox="allow-scripts allow-same-origin">` (both declaring `color-scheme: light dark`, so the view's
  `prefers-color-scheme` is the app's appearance), and the view's HTML is served with the Content Security
  Policy built from its `csp` as a response header (`MCPAppCSP`): `default-src 'none'`; scripts and styles inline or
  from `resourceDomains`; images, fonts and media also as `data:`; `connect-src` and `frame-src` only to the declared
  origins (`'none'` without); `object-src 'none'`; `base-uri 'self'` unless declared; `form-action 'none'`. Only plain
  `https` or `wss` origins (with a `*.` subdomain or a port at most) are taken from a server. The bridge script runs in
  an isolated content world of the outer page, the only place its message handler exists; it passes on what the
  view's frame posts and posts Yardlet's answers into that frame. Each document loads once and every other navigation
  is cancelled; `window.open` makes nothing, downloads are cancelled, camera and microphone are refused, and dialogs
  answer at once. A link the person clicks in a view opens as the view's `ui/open-link` does. A web process that ends,
  or a view that does not send `ui/initialize` within ten seconds, leaves the row's text with "Show view again".
- **Hosting on Windows** (`EmbeddedPage`). One WebView2 control per drawn view, in an InPrivate profile of its own
  ("Views"), so it shares nothing with the browser panel's pages, and what it stores goes when the last view closes. The
  same two documents come from `https://host-<random>.invalid` and `https://view-<random>.invalid`, answered inside the
  app (`webResourceRequested`); a request for any other `.invalid` name gets 404, and none reaches the network. WebView2
  has no isolated content world, so the outer page's script is part of that page, let in by a nonce, and the app takes
  messages from the outer page only; the view cannot reach it, being another origin in a sandboxed frame. With each
  message goes whether the person is clicking in the page (`navigator.userActivation`), which following up, opening a
  link and copying need. Every other navigation, window, download, permission, dialog and app link is refused, host
  objects and DevTools are off, and the right-click menu holds only editing and the row's own commands. The wheel
  goes to the page under the pointer and the keys to the page clicked last, so a page that cannot scroll further hands the
  wheel's distance, the arrow keys, Page Up, Page Down, Space, Home and End to the conversation (`PageScroll`), unless it
  used them itself or the key belongs to a field. A mail's page does the same.
- **The bridge** (`MCPAppBridge`). `ui/initialize` answers with the supported protocol version, `hostInfo` Yardlet, the capabilities
  `openLinks`, `serverTools`, `serverResources` and `logging`, and `hostContext`: the tool as its server listed it,
  `theme`, style variables as `light-dark()` pairs, `displayMode` `inline`, `maxHeight` 600, locale, time zone and
  `desktop`. Only after `ui/notifications/initialized` does Yardlet send `tool-input` and `tool-result`. A theme change
  sends `host-context-changed`; `ui/resource-teardown` goes before a view is taken down, which waits up to a second.
  `tools/call` and `resources/read` (only `ui://` of the same connector) run at most four at a time per view.
  `ui/open-link` opens `http` and `https` as a link in the conversation opens (the task's browser panel), one a second
  at most. `ui/request-display-mode` answers `inline`. `ui/message` and `ui/update-model-context` are refused: nothing
  a view says reaches the task. Logs are dropped, and messages over 1 MB or not JSON-RPC are not read.
- **A view's calls** (`ConnectorCenter.callFromView`). They run through `callConnectorTool` under the task, with the
  checks a model's call gets: the connector on in the task and connected, Yardlet's own servers' schemas, one time
  limit, a change never sent twice. A tool not marked `readOnlyHint: true` first asks the person on the task's request
  card ("Allow the GitHub view to create pull request?", with the arguments), in every permission mode: the view's
  script can call without a click, so a click in it is not consent. Declining answers the view with an error. A view
  drawn again asks again. Nothing a view calls reaches the harness or the model.
- **Cost.** A view's web view is made only when its row is on screen, told by the row's AppKit container from the
  conversation's scroll view (each turn is drawn in a hosting view of its own). At most four are live across the app
  (`MCPAppViewPool`); past that the least recently seen one off screen is torn down and keeps its height until seen
  again. The row compares equal on its item, so a streamed turn does not redraw it, and nothing but the bridge's
  messages reaches a live view.
- **Leaving nothing behind.** There is no setting. Kept results, read views, web views and their data stores are in
  memory only.
- Codex visualizations are drawn in the same hosting ([CONVERSATION_MEDIA](CONVERSATION_MEDIA.md), "Codex
  visualizations").
