#!/usr/bin/env python3
"""Loopback-only pages for browser panel QA: the QA page at / (keys, composition, find, tooltip,
dialogs, file input, drop zone, download link), /second, /download (an attachment),
/animation (a page that repaints every frame), /a11y (landmarks, headings, form controls, list,
table, image, iframe, a positioned button and one far down the page), /large (a page with
thousands of accessibility nodes), and for page load errors /slow?ms=N (answers after N ms),
/slow-redirect (redirects to /second after 1.5 s), /spa (moves with history.pushState) and
/no-content (204), and for a page that stops responding /busy (#loop holds the main thread for
?ms=N milliseconds when clicked, or for good with ms=0), and for the caret and keys /login (a text
and a password field, large and empty so the caret's pixels can be found; it records how old each
input event is and moves as an SPA does, by pushState, after a click on #go or Enter in #pass;
?autofocus=<id> gives that field autofocus, and window.__restored says whether it came back from the
back-forward cache), /login-frame?src=<url> (that page in a frame at the top
left), and for the vault for agents /vault/login (a sign-in form), /vault/get and /vault/elsewhere (sign-ins that would
send the password where it does not belong, VAULT_GET below), /vault/react (fields kept the way React keeps
controlled inputs), /vault/otp (a one-time code field and six one-digit boxes, checked against RFC 6238's
test key in the page), /vault/otp/setup (a site's two-factor setup: a QR code of an otpauth:// address and a
field for the first code, checked against the QR code's test key), /vault/otp/agent-setup (a setup page with only the
first code's field, whose QR code the QA draws in; ?second takes another test key), /vault/otp/export (a picture of Google
Authenticator's export QR code with two TOTP accounts and one counter-based one, all test keys), /vault/otp/dialog (a
two-step dialog shaped like Instagram's, whose code field only a label after it names, checked against RFC 6238's test
key), /vault/otp/decoys (fields that are not code fields: search, phone, a card's, postal code, promo code, birth year
and password), /vault/otp/cases (fields of other sites and languages, each with what the code field rule should say of
it), /isolation (a blank page whose cookies and localStorage the QA reads and sets), /cacheable/<any> (2 MiB of
random bytes that any cache may keep for a day, so each address fills a profile's HTTP cache by that much), /vault/reveal (a password field with a show button), /vault/step (a first step with the email only), /vault/signup (a
sign-up form whose new password and confirmation fields carry passwordrules; ?slow keeps the page busy as the password
goes in), /vault/change (a password change form for person@example.test: current, new and confirmation fields, none
marked, the current one told apart by its label), /vault/change-dialog (VAULT_CHANGE_DIALOG below), /vault/recover (a
recovery's new password form with no username), /vault/reset-dialog (VAULT_RESET_DIALOG below), /vault/first and /vault/second (a sign-in in two steps, VAULT_FIRST
below), /vault/iam (an account, username and password, VAULT_IAM below), /vault/org and /vault/plain-change (a sign-in
with an organization's secrets beside the person's, and a change form that says nothing, VAULT_ORG and VAULT_PLAIN_CHANGE
below), /vault/address and /vault/card (a checkout's
address and card forms, VAULT_ADDRESS and VAULT_CARD below), /vault/frame?src= and /vault/frame-signin (a page that
holds the frame at src, and a sign-in form for a frame, VAULT_FRAME below) and /vault/webauthn (a blank
page for WebAuthn on localhost), /passkey (a sign-in form with passkey autofill and the passkey requests sites
make, started by window.passkey(kind)), for what ordinary sites ask of a browser /compat (window.compat(kind)
starts each request and window.qa.compat says how it ended; links to other apps' addresses, mailto:, tel: and one
no app opens; a wallet button shown only with the Payment Request API; /compat/frame is its cross-site frame,
loaded from localhost), /basic-auth (HTTP Basic authentication, user qa and password secret), /compat/doc.pdf (a one-page
PDF) and the same pages over HTTPS with a self-signed certificate on a second port, for the full-page screenshot /tall (the window scrolls: a header,
a 100vh band, five sections and a footer, each its own color, 4086 px tall in an 800 px viewport), and for a
card checkout /checkout (a card form posting to /checkout/done), /checkout/address (a shipping address form),
/checkout/wallet (a wallet button's Payment Request) and the card issuer's check (3-D Secure) on another port
reached as localhost, another site: /checkout/frame (in frames, posting to the issuer and back), /checkout/redirect
(the whole page posts to the issuer and back) and /checkout/popup (a new window that answers window.opener), and
a sign-in's cookie check across two sites, /cookie-check/start (COOKIE_SIGN_IN below), a sign-in whose cookies the
site sets and deletes host-only, /shapes/login (SHAPES_LOGIN below), for picking an element
/pick (PICK below), and for the agent's browser use /viewport (what the page sees of its screen size, device and color
scheme, and a tap target), /frames (an open and a closed shadow root, a frame from this site and one from another that
holds a frame from this site again) and /handoff (a check only the person passes), and for video /media (MEDIA below)
with the files media-fixtures.swift wrote to the output directory's media folder under /media/<name>, and for a tab
shown again after it was hidden /idle?n=N (striped edge to edge, IDLE_PAGE below), and for timing a remote device's view
of a tab /remote-perf (remote_perf_page below).
Each records what the page received in window.qa."""
import time
import argparse
import base64
import ssl
import subprocess
import threading
import html
import json
import secrets
from urllib.parse import parse_qs, unquote
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--output-dir', required=True, type=Path)
parser.add_argument('--port', type=int, default=0)
args = parser.parse_args()
args.output_dir.mkdir(parents=True, exist_ok=True)

# Picking an element for the composer: a button deep in a card (no id, two classes, a sibling of the
# same kind), a counter whose clicks show whether the page or the picker took them, and a form whose
# fields the QA fills (typed values, a hidden token, a password and a value the vault "filled" shown as
# text), none of which may leave in the element's context or show in its capture.
PICK = '''<!doctype html>
<html lang="en"><meta charset="utf-8"><title>Pick</title>
<style>
  body { font: 15px -apple-system, system-ui, sans-serif; margin: 24px; background: #fff; color: #222; }
  main { display: flex; flex-direction: column; gap: 16px; max-width: 520px; }
  section.card { padding: 12px 16px; border: 1px solid #ccd; border-radius: 8px; }
  button.primary { background: #1a73e8; color: #fff; border: 0; border-radius: 6px; padding: 10px 22px; font: inherit; }
  form { display: grid; gap: 8px; padding: 12px; border: 1px solid #ccd; border-radius: 8px; }
  input, textarea { font: 16px -apple-system, system-ui, sans-serif; padding: 8px; border: 1px solid #999; border-radius: 4px;
    background: #fff; color: #000; }
</style>
<main>
  <section class="card"><h2>First</h2><button class="primary">Other</button></section>
  <section class="card"><h2>Second</h2><button class="primary large" data-qa="target">Save changes</button>
    <button id="count" onclick="window.qa.clicks++">Count</button></section>
  <form id="account" onsubmit="return false">
    <input id="name" name="name">
    <input id="pw" type="password" name="pw">
    <input type="hidden" name="csrf" value="csrf-hidden-3">
    <textarea id="notes" name="notes">default-note-5</textarea>
    <span id="reveal"></span>
  </form>
</main>
<script>window.qa = {clicks: 0};</script>
</html>'''

# The full-page screenshot's page: bands of known height and color, so a capture shows whether each
# comes once and in order. window.qa.resizes counts the page's resize events.
# What a remote device's picture of a page must show (BrowserHostRemoteFramesQA): a dark page, with text, a 2D canvas, a
# WebGL canvas and a video, each at a fixed place of the 1280 by 800 page.
REMOTE_FRAMES = '''<!doctype html>
<html><meta charset="utf-8"><title>Remote frames</title>
<style>
html, body { margin: 0; height: 100%; background: #111214; color: #e9e9ea; font: 24px sans-serif; overflow: hidden; }
canvas, video { position: absolute; top: 140px; width: 320px; height: 240px; }
#flat { left: 40px; } #gl { left: 400px; } #clip { left: 760px; }
</style>
<h1>A dark page</h1>
<canvas id="flat" width="320" height="240"></canvas><canvas id="gl" width="320" height="240"></canvas>
<video id="clip" src="/media/h264.mp4" muted playsinline preload="auto"></video>
<script>
const flat = document.getElementById('flat').getContext('2d');
flat.fillStyle = 'rgb(230, 50, 40)';
flat.fillRect(0, 0, 320, 240);
const gl = document.getElementById('gl').getContext('webgl', {preserveDrawingBuffer: true});
gl.clearColor(0.1, 0.85, 0.3, 1);
gl.clear(gl.COLOR_BUFFER_BIT);
</script></html>'''

# What a remote device copies from a page (BrowserHostRemoteCopyQA): a Copy button that writes the clipboard with the
# async Clipboard API, one that copies a selected textarea with execCommand, a word to select, a plain field, a
# password field, and a link to a page that writes the clipboard as it loads (REMOTE_COPY_NEXT). window.qa records what
# the page's copies reported.
REMOTE_COPY = '''<!doctype html>
<html><meta charset="utf-8"><title>Remote copy</title>
<style>
body { margin: 0; padding: 32px; font: 22px sans-serif; }
button, input, p { display: block; margin: 0 0 20px; font: inherit; }
input { width: 360px; }
</style>
<p>sk-qa-0123456789abcdef</p>
<button id="copy">Copy key</button>
<button id="legacy">Copy with execCommand</button>
<p id="words">Pomegranate orchard</p>
<input id="field" value="plain field text">
<input id="pass" type="password" autocomplete="off">
<p id="status">idle</p>
<a id="next" href="/remote-copy-next">Next page</a>
<script>
window.qa = {copied: [], failed: []};
const status = document.getElementById('status');
document.getElementById('copy').onclick = () => navigator.clipboard.writeText('sk-qa-0123456789abcdef').then(
  () => { qa.copied.push('copy'); status.textContent = 'Copied'; },
  error => { qa.failed.push(String(error)); status.textContent = 'Failed'; });
document.getElementById('legacy').onclick = () => {
  const area = document.createElement('textarea');
  area.value = 'legacy-copied-text';
  document.body.appendChild(area);
  area.select();
  qa.copied.push('legacy:' + document.execCommand('copy'));
  area.remove();
};
</script></html>'''

REMOTE_COPY_NEXT = '''<!doctype html>
<html><meta charset="utf-8"><title>Remote copy next</title>
<p id="status">loading</p>
<script>
window.qa = {copied: [], failed: []};
navigator.clipboard.writeText('loaded-page-text').then(
  () => { qa.copied.push('load'); document.getElementById('status').textContent = 'Copied'; },
  error => { qa.failed.push(String(error)); document.getElementById('status').textContent = 'Failed'; });
</script></html>'''

TALL = '''<!doctype html>
<html><meta charset="utf-8"><title>Tall</title>
<script>window.qa = {resizes: 0}; addEventListener('resize', () => window.qa.resizes++)</script>
<style>
  body { margin: 0; font: 40px -apple-system, sans-serif; }
  body > * { display: flex; align-items: center; justify-content: center; }
  header { height: 120px; background: rgb(34, 34, 68); color: white; }
  .hero { height: 100vh; background: rgb(255, 102, 221); }
  section { height: 600px; }
  footer { height: 166px; background: rgb(32, 128, 64); color: white; }
</style>
<header>Header</header>
<div class="hero">100vh</div>
<section style="background: rgb(224, 64, 64)">Section 1</section>
<section style="background: rgb(64, 192, 64)">Section 2</section>
<section style="background: rgb(64, 64, 224)">Section 3</section>
<section style="background: rgb(224, 192, 32)">Section 4</section>
<section style="background: rgb(32, 192, 192)">Section 5</section>
<footer>Footer</footer>
</html>'''

PAGE = '''<!doctype html>
<html lang="ko"><meta charset="utf-8"><title>Browser QA</title>
<style>
body{font:16px -apple-system,system-ui;margin:24px;background:#faf9f6;color:#30332f}
input{font:inherit;padding:8px;width:70%}button{font:inherit;padding:6px 12px}
#drop{margin:12px 0;padding:18px;border:2px dashed #999}
</style>
<h1>Browser QA</h1>
<p><label for="name">Name</label> <input id="name" placeholder="Enter your name" autocomplete="off"></p>
<p><label for="nickname">Nickname</label> <input id="nickname" autocomplete="off"></p>
<p>needle one, needle two, <span id="tip" title="Tooltip text">needle three (hover for a tooltip)</span></p>
<p><button id="arm-unload" type="button">Ask before leaving</button>
<a id="download" href="/download">Download a file</a> <a href="/second">Second page</a>
<a id="blank-link" href="/second" target="_blank">Open in a new window</a></p>
<p><input id="file" type="file"></p>
<div id="drop">Drop a file here</div>
<select id="color"><option>Red</option><option>Green</option><option>Blue</option></select>
<script>
window.qa = {keys: []};
const field = document.getElementById('name');
field.addEventListener('keydown', e => window.qa.keys.push(`${e.key}/${e.code}/${e.keyCode}`));
for (const type of ['compositionstart', 'compositionupdate', 'compositionend']) {
  field.addEventListener(type, e => console.log(type, e.data));
}
document.getElementById('arm-unload').addEventListener('click', () => {
  window.onbeforeunload = e => { e.preventDefault(); e.returnValue = ''; };
});
const drop = document.getElementById('drop');
drop.addEventListener('dragover', e => e.preventDefault());
drop.addEventListener('drop', e => {
  e.preventDefault();
  const file = e.dataTransfer.files[0];
  window.qa.dropped = file ? `${file.name}:${file.size}` : 'none';
});
</script>
</html>'''

# The panel's everyday browsing (BrowserHostEverydayQA): a link and an image at known places, and text to find.
EVERYDAY = '''<!doctype html><meta charset="utf-8"><title>Everyday</title><style>body{margin:0;font:20px -apple-system}
#link{display:block;width:300px;height:60px;line-height:60px}#img{display:block;width:100px;height:100px}</style>
<a id="link" href="/second?everyday">Next page</a>
<a id="local" href="file:///etc/hosts" style="position:absolute;left:400px;top:0;width:200px;height:60px">Local file</a><img id="img" src="/icon-green.png" alt="Green">
<p>Yardlet yardlet YARDLET</p>'''

SECOND = '''<!doctype html><meta charset="utf-8"><title>Second</title><link rel="icon" href="/icon-blue.png"><h1>Second page</h1>
<a href="/">Back to the QA page</a>'''

ANIMATION = '''<!doctype html>
<html><meta charset="utf-8"><title>Animation</title>
<style>#box{width:120px;height:120px;background:#3b6fd8;border-radius:12px;will-change:transform}</style>
<h1>Animation</h1><div id="frames">0</div><div id="box"></div>
<script>
let frames = 0;
function tick(time) {
  frames += 1;
  document.getElementById('frames').textContent = frames;
  document.getElementById('box').style.transform = `translateX(${(time / 4) % 300}px) rotate(${time / 10}deg)`;
  requestAnimationFrame(tick);
}
requestAnimationFrame(tick);
</script>
</html>'''


ACCESSIBILITY = """<!doctype html>
<html lang="en"><meta charset="utf-8"><title>Accessibility QA</title><link rel="icon" href="/icon-green.png">
<style>
body{font:16px -apple-system,system-ui;margin:0;padding:24px;background:#fff;color:#222}
#box{position:absolute;left:400px;top:120px;width:200px;height:40px;margin:0;padding:0;border:0;background:#dde}
iframe{width:320px;height:80px;border:1px solid #999}
</style>
<header><nav aria-label="Primary"><a id="link" href="/second">Second page</a> <a href="#bottom">Jump down</a></nav></header>
<main>
<h1>Accessibility QA</h1>
<button type="button" id="box">Positioned box</button>
<h2>Form</h2>
<form onsubmit="return false">
<p><label for="email">Email</label> <input id="email" type="email" placeholder="you@example.com"></p>
<p><label><input id="agree" type="checkbox"> I agree</label></p>
<fieldset><legend>Size</legend>
<label><input type="radio" name="size" id="small" checked> Small</label>
<label><input type="radio" name="size" id="big"> Large</label></fieldset>
<p><label for="fruit">Fruit</label> <select id="fruit"><option>Apple</option><option>Banana</option><option>Cherry</option></select></p>
<p><label for="notes">Notes</label> <textarea id="notes"></textarea></p>
<p><button type="button" id="press">Press me</button> Presses: <span id="count">0</span></p>
</form>
<h2>List</h2>
<ul id="list"><li>First item</li><li>Second <a href="/second">item link</a></li><li>Third item</li></ul>
<h2>Table</h2>
<table id="table"><caption>Scores</caption>
<thead><tr><th>Name</th><th>Score</th></tr></thead>
<tbody><tr><td>Kim</td><td>90</td></tr><tr><td>Lee</td><td>85</td></tr></tbody></table>
<p><img id="logo" alt="Yardlet logo" width="40" height="40"
 src="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='40' height='40'%3E%3Crect width='40' height='40' fill='%233b6fd8'/%3E%3C/svg%3E"></p>
<iframe id="frame" title="Embedded frame" srcdoc="<button id='inner' style='margin:10px'>Inner button</button>"></iframe>
<div style="height:1600px"></div>
<button type="button" id="bottom">Bottom button</button>
</main>
<script>
window.qa = {presses: 0, inputs: 0, changes: 0};
document.getElementById('press').addEventListener('click', () => {
  window.qa.presses += 1;
  document.getElementById('count').textContent = String(window.qa.presses);
});
document.getElementById('email').addEventListener('input', () => window.qa.inputs += 1);
document.getElementById('fruit').addEventListener('change', () => window.qa.changes += 1);
</script>
</html>"""


def large_page():
    rows = ''.join(f'<tr><td>Row {i}</td><td>{i * 3}</td><td><a href="/second?r={i}">Open {i}</a></td>'
                   f'<td><input type="checkbox" aria-label="Pick {i}"></td></tr>' for i in range(500))
    items = ''.join(f'<li><a href="/second?i={i}">Item {i}</a> with some text about item {i}.</li>'
                    for i in range(2000))
    paragraphs = ''.join(f'<p>Paragraph {i}: the quick brown fox jumps over the lazy dog, '
                         f'again and again, line after line of ordinary page text.</p>' for i in range(500))
    return f"""<!doctype html><html lang="en"><meta charset="utf-8"><title>Large page</title>
<h1>Large page</h1><table><thead><tr><th>Name</th><th>Value</th><th>Link</th><th>Pick</th></tr></thead>
<tbody>{rows}</tbody></table><ul>{items}</ul>{paragraphs}<button id="last">Last button</button></html>"""


def remote_perf_page():
    """A long documentation-like page for timing a remote device's view of a tab (BrowserHostRemoteTabPerf): a bar
    that stays at the top holds a text field and two blocks whose colors count, in base 8, the text field's input
    events and the page's wheel events, so each picture says how much of the device's input it shows."""
    sections = ''.join(
        f'<section><h2>Section {i}: configuring the release pipeline</h2>'
        f'<p>Paragraph {i}a. Releases are cut from the main branch once every check passes; the notes list each '
        f'change since the last tag, grouped by area, with a link to its pull request and its author.</p>'
        f'<p>Paragraph {i}b. A draft release keeps its assets private until it is published. Upload the signed '
        f'archive, its checksum and the appcast entry, then publish to make all three visible together.</p>'
        f'<pre>git tag -s v1.{i}.0 -m "Release 1.{i}.0"\ngit push origin v1.{i}.0\ngh release create v1.{i}.0 --draft</pre>'
        f'<div class="band" style="background:hsl({(i * 37) % 360} 60% 70%)"></div>'
        f'<p>Paragraph {i}c. If a check fails after the tag is pushed, delete the draft, fix the cause on main, '
        f'and tag again with the next patch number rather than moving the tag.</p></section>'
        for i in range(120))
    return f"""<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><title>Remote perf</title>
<style>body{{margin:0;font:16px/1.5 -apple-system,sans-serif;color:#1f2328;background:#fff}}
#bar{{position:fixed;top:0;left:0;right:0;height:56px;background:#f6f8fa;border-bottom:1px solid #d0d7de;display:flex;
align-items:center;padding:0 8px;gap:6px;z-index:2}}
#field{{flex:1;min-width:0;height:36px;font:18px -apple-system;padding:0 8px;caret-color:transparent;border:1px solid #888;
outline:none;background:#fff;color:#000}}
.mark{{width:36px;height:36px;flex:none}} main{{padding:72px 16px 16px}} h2{{font-size:22px;margin:24px 0 8px}}
pre{{background:#f6f8fa;padding:12px;overflow:auto;font:13px/1.4 ui-monospace,monospace;white-space:pre-wrap}}
.band{{height:28px;border-radius:6px}}</style>
<div id="bar"><input id="field" autocomplete="off" spellcheck="false"><div class="mark" id="m0"></div>
<div class="mark" id="m1"></div></div><main>{sections}</main>
<script>
const colors = ['#000000', '#ff0000', '#00ff00', '#0000ff', '#ffff00', '#ff00ff', '#00ffff', '#ffffff'];
let inputs = 0, wheels = 0;
function show() {{
  const count = inputs + wheels;
  m0.style.background = colors[count % 8];
  m1.style.background = colors[Math.floor(count / 8) % 8];
}}
show();
field.addEventListener('input', () => {{ inputs++; show(); }});
addEventListener('wheel', () => {{ wheels++; show(); }}, {{passive: true}});
window.qa = {{
  reset() {{ scrollTo(0, 0); field.value = ''; inputs = 0; wheels = 0; show(); field.focus(); return true; }},
  counts() {{ return {{inputs, wheels, scrollY: Math.round(scrollY)}}; }}
}};
field.focus();
</script></html>"""


SPA = '''<!doctype html><meta charset="utf-8"><title>SPA</title><h1 id="where">SPA home</h1>
<a id="push" href="/spa/b" onclick="event.preventDefault(); history.pushState({}, '', '/spa/b');
document.querySelector('#where').textContent = 'SPA b'">Go to b</a>
<a id="no-content" href="/no-content">No content</a> <a id="scheme" href="x-yardlet-qa://open">Other scheme</a>'''

BUSY = '''<!doctype html><meta charset="utf-8"><title>Busy</title><h1>Busy page</h1>
<button id="loop" style="font-size:24px;padding:12px 20px">Hold the main thread</button>
<script>
const ms = Number(new URLSearchParams(location.search).get('ms') || '0');
document.querySelector('#loop').addEventListener('click', () => {
  const end = ms > 0 ? Date.now() + ms : Infinity;
  while (Date.now() < end) {}
  document.title = 'Busy (done)';
});
</script>'''

SLOW = '''<!doctype html><meta charset="utf-8"><title>Slow</title><h1>Slow page</h1>'''

SELECT_TEST = '''<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>Select Test</title>
<style>body{font:16px -apple-system,system-ui;margin:24px;background:#fff;color:#222}select{font:inherit;padding:4px}</style>
<h1>Select Popup Test</h1>
<p><label for="color">Color</label>
<select id="color"><option value="red">Red</option><option value="green">Green</option><option value="blue">Blue</option></select></p>
<p id="result">selected: red</p>
<script>
document.getElementById('color').addEventListener('change', e => {
  document.getElementById('result').textContent = 'selected: ' + e.target.value;
});
</script>'''

SELECT_FRAME = '''<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>Select Frame</title>
<style>body{font:14px -apple-system,system-ui;margin:8px;background:#f4f4f4}select{font:inherit;padding:4px}</style>
<label for="fruit">Fruit</label>
<select id="fruit"><option value="apple">Apple</option><option value="banana">Banana</option><option value="cherry">Cherry</option></select>
<p id="result">selected: apple</p>
<script>
document.getElementById('fruit').addEventListener('change', e => {
  document.getElementById('result').textContent = 'selected: ' + e.target.value;
  parent.postMessage({selectFrame: e.target.value}, '*');
});
</script>'''
LOGIN = '''<!doctype html><meta charset="utf-8"><title>Login</title>
<style>body{margin:24px;background:#fff;font:16px -apple-system} input{display:block;width:280px;height:40px;
margin:0 0 16px;padding:0 10px;border:1px solid #bbb;background:#fff;color:#000;font:24px -apple-system;outline:none}</style>
<form onsubmit="return false"><input id="user" autocomplete="off">
<input id="pass" type="password" autocomplete="off"><button id="go" type="button">Sign in</button></form>
<div id="done"></div>
<script>
// How old each input event is when the page gets it (event.timeStamp against performance.now()).
window.__input = [];
// Whether the page came back from the back-forward cache.
addEventListener('pageshow', e => { window.__restored = e.persisted });
for (const type of ['keydown', 'mousedown', 'wheel'])
  addEventListener(type, e => __input.push([type, Math.round(performance.now() - e.timeStamp)]), true);
// A soft navigation, as an SPA moves after a click or Enter: pushState, then new content painted.
let moves = 0;
function move() {
  moves += 1;
  history.pushState({}, '', '/login/step' + moves);
  document.querySelector('#done').innerHTML = '<h1 style="font-size:64px">Step ' + moves + '</h1>';
  document.title = 'Login step ' + moves;
}
document.querySelector('#go').addEventListener('click', move);
document.querySelector('#pass').addEventListener('keydown', e => { if (e.key === 'Enter') move() });
</script>'''

# The login page from another site (?src=) in a frame at the top left, so its fields are where /login has them.
LOGIN_FRAME = '''<!doctype html><meta charset="utf-8"><title>Login frame</title><body style="margin:0">
<iframe id="frame" src="SRC" style="display:block;border:0;width:100%;height:400px"></iframe>'''


VAULT_LOGIN = '''<!doctype html><meta charset="utf-8"><title>Vault sign-in</title>
<form id="form" method="post"><label>Email <input id="user" name="user" autocomplete="username"></label>
<label>Password <input id="pass" name="pass" type="password" autocomplete="current-password"></label>
<label>Note <input id="note" name="note"></label><button id="go">Sign in</button></form>
<script>
window.qa = {inputs: {user: 0, pass: 0}, trusted: [], submitted: null};
for (const id of ['user', 'pass']) document.getElementById(id).addEventListener('input', e => {
  window.qa.inputs[id] += 1; window.qa.trusted.push(e.isTrusted); });
document.getElementById('form').addEventListener('submit', e => { e.preventDefault();
  window.qa.submitted = {user: user.value, pass: pass.value, note: note.value}; });
</script>'''

# A sign-in inside a frame (docs/BROWSER_VAULT_DESIGN.md, "Binding to sites"): /vault/frame?src=<address> holds the
# frame at that address (which may be another /vault/frame, for a chain of frames), and /vault/frame-signin is a sign-in
# form that tells the top page what its fields hold on each input and on its submission (window.qa.framed there), since
# a page of another origin cannot read them.
VAULT_FRAME = """<!doctype html><meta charset="utf-8"><title>Vault frame page</title><p>Frame page</p>
<iframe id="frame" title="Sign-in frame" width="520" height="260"></iframe>
<script>window.qa = {framed: null};
addEventListener('message', e => { if (e.data && e.data.qaFrame) window.qa.framed = e.data; });
document.getElementById('frame').src = new URLSearchParams(location.search).get('src') || '/vault/frame-signin';</script>"""

VAULT_FRAME_SIGNIN = """<!doctype html><meta charset="utf-8"><title>Vault frame sign-in</title>
<form id="form" method="post" action="/vault/landed"><label>Email <input id="user" name="user" autocomplete="username"></label>
<label>Password <input id="pass" name="pass" type="password" autocomplete="current-password"></label>
<button id="go">Sign in</button></form>
<script>
const tell = submitted => top.postMessage({qaFrame: true, origin: location.origin, user: user.value, pass: pass.value,
  submitted}, '*');
for (const field of [user, pass]) field.addEventListener('input', () => tell(false));
document.getElementById('form').addEventListener('submit', e => { e.preventDefault(); tell(true); });
</script>"""

# Sign-ins that would send a filled password where it does not belong (docs/BROWSER_VAULT_DESIGN.md, "Filled values
# and addresses"): /vault/get (a form without a method or a script of its own, so the browser puts its fields in the
# address; #js builds such an address itself and #nested puts one inside another's query) and /vault/elsewhere (a form
# posting to the other site, 127.0.0.1 for localhost). Each goes to /vault/landed; the QA asks /qa/landed how many
# requests arrived there.
VAULT_GET = '''<!doctype html><meta charset="utf-8"><title>Vault GET sign-in</title>
<form id="form" action="/vault/landed"><label>Email <input id="user" name="email" autocomplete="username"></label>
<label>Password <input id="pass" name="password" type="password" autocomplete="current-password"></label>
<button id="go">Sign in</button></form>
<button id="js" onclick="location.href = '/vault/landed?p=' + encodeURIComponent(pass.value)">Script sign-in</button>
<button id="nested" onclick="location.href = '/vault/landed?next=' + encodeURIComponent('/home?p=' + encodeURIComponent(pass.value))">Nested sign-in</button>'''

VAULT_ELSEWHERE = '''<!doctype html><meta charset="utf-8"><title>Vault elsewhere</title>
<form id="form" method="post"><label>Email <input id="user" name="email" autocomplete="username"></label>
<label>Password <input id="pass" name="password" type="password" autocomplete="current-password"></label>
<button id="go">Sign in</button></form>
<script>
const other = location.hostname === 'localhost' ? '127.0.0.1' : 'localhost';
form.action = location.protocol + '//' + other + ':' + location.port + '/vault/landed';
</script>'''

VAULT_LANDED = '<!doctype html><meta charset="utf-8"><title>Vault landed</title><h1>Landed</h1>'
# How many requests reached /vault/landed, which /qa/landed answers: the QA app asks over loopback rather than reading
# this server's log from its folder.
landed = 0

VAULT_REACT = '''<!doctype html><meta charset="utf-8"><title>Vault controlled</title>
<form id="form"><input id="user" autocomplete="username"><input id="pass" type="password"><button>Sign in</button></form>
<script>
// React keeps the value it last set on the element (a property on the instance) and takes an input
// event only when the element's value differs from it, then renders its state back into the element.
const state = {user: '', pass: ''};
const native = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value');
for (const id of ['user', 'pass']) {
  const node = document.getElementById(id);
  let tracked = node.value;
  Object.defineProperty(node, 'value', {configurable: true, get() { return native.get.call(this); },
    set(v) { tracked = String(v); native.set.call(this, v); }});
  node.addEventListener('input', () => {
    const value = native.get.call(node);
    if (value === tracked) return;
    tracked = value; state[id] = value; node.value = state[id];
  });
}
window.qa = {submitted: null};
document.getElementById('form').addEventListener('submit', e => { e.preventDefault(); window.qa.submitted = {...state}; });
</script>'''

# RFC 6238's SHA-1 test key, "12345678901234567890", six digits, 30 seconds: check(code) says whether a code is the
# current one or the one before.
OTP_CHECK = '''async function expected(offset) {
  const key = await crypto.subtle.importKey('raw', new TextEncoder().encode('12345678901234567890'),
    {name: 'HMAC', hash: 'SHA-1'}, false, ['sign']);
  const counter = Math.floor(Date.now() / 1000 / 30) + offset;
  const message = new ArrayBuffer(8); new DataView(message).setUint32(4, counter);
  const hash = new Uint8Array(await crypto.subtle.sign('HMAC', key, message));
  const o = hash[19] & 15;
  const binary = ((hash[o] & 127) << 24) | (hash[o + 1] << 16) | (hash[o + 2] << 8) | hash[o + 3];
  return String(binary % 1000000).padStart(6, '0');
}
async function check(code) { return [await expected(0), await expected(-1)].includes(code); }'''

VAULT_OTP = '''<!doctype html><meta charset="utf-8"><title>Vault code</title>
<form id="one"><input id="code" autocomplete="one-time-code" inputmode="numeric" maxlength="6"><button>Verify</button></form>
<form id="boxes"><span id="digits">''' + ''.join(f'<input id="d{i}" maxlength="1" inputmode="numeric">' for i in range(6)) + '''</span><button>Verify</button></form>
<script>
''' + OTP_CHECK + '''
window.qa = {one: null, boxes: null};
document.getElementById('one').addEventListener('submit', async e => { e.preventDefault();
  window.qa.one = await check(document.getElementById('code').value); });
document.getElementById('boxes').addEventListener('submit', async e => { e.preventDefault();
  window.qa.boxes = await check([0, 1, 2, 3, 4, 5].map(i => document.getElementById('d' + i).value).join('')); });
</script>'''

# A two-step verification dialog shaped like Instagram's (vault §14.3): the code field has no name, length, numeric
# input or autocomplete, only a label after it, and the dialog around it says what it asks for. The page's search
# field comes first. Its continue button, outside the form, submits it once six characters are in.
VAULT_OTP_DIALOG = '''<!doctype html><meta charset="utf-8"><title>Vault two-step dialog</title>
<header><input aria-label="검색 입력" placeholder="검색"></header>
<div role="dialog" aria-labelledby="title"><h2 id="title">Two Step Verification</h2><button type="button">닫기</button>
<h2>내 인증 앱으로 이동</h2><span>회원님이 설정한 2단계 인증 앱에 표시된 이 계정의 6자리 코드를 입력하세요.</span>
<form id="two-step"><div><input id="code" type="text" dir="ltr" autocomplete="off"></div><label for="code">코드</label></form>
<label><input type="checkbox" checked> 이 기기를 믿을 수 있는 기기로 설정하고 이후에 이 단계 건너뛰기</label>
<button type="button" id="continue" disabled>계속</button><button type="button">다른 방법 시도</button></div>
<script>
''' + OTP_CHECK + '''
window.qa = {code: null};
const code = document.getElementById('code'), form = document.getElementById('two-step');
code.addEventListener('input', () => { document.getElementById('continue').disabled = code.value.length < 6; });
document.getElementById('continue').addEventListener('click', () => form.requestSubmit());
form.addEventListener('submit', async e => { e.preventDefault(); window.qa.code = await check(code.value); });
</script>'''

# Fields a one-time code must not go into, though each is short, numeric or says "code" (vault §14.3), under a heading
# about turning two-step verification on.
VAULT_OTP_DECOYS = '''<!doctype html><meta charset="utf-8"><title>Vault not code fields</title>
<h1>Two-step verification</h1><p>Turn it on and we text a 6-digit code to your phone when you sign in.</p>
<form id="search"><input name="q" aria-label="Search" placeholder="Search"></form>
<form id="phone"><label>Phone number <input type="tel" name="phoneNumber" maxlength="11" inputmode="numeric"></label></form>
<form id="card"><label>Card number <input name="cardNumber" inputmode="numeric" maxlength="19"></label>
<label>Expiry <input name="expiry" maxlength="5"></label>
<label>Security code <input name="securityCode" inputmode="numeric" maxlength="4"></label></form>
<form id="address"><label>Postal code <input name="zip" inputmode="numeric" maxlength="5"></label>
<label>Promo code <input name="promoCode" maxlength="8"></label>
<label>Birth year <input name="birthYear" inputmode="numeric" maxlength="4"></label></form>
<form id="sign-in"><label>Password <input type="password" name="password"></label></form>'''

# Fields from sites and languages the pages above do not show, for the code field rule itself (vault §14.3): each
# section's data-fill and data-offer say what isCodeField and looksLikeCodeField should answer for its data-target
# field. window.qa.read(isCodeField, looksLikeCodeField) puts each section on the page alone, as a page would show it,
# and gives the number of sections and the names of those read otherwise.
VAULT_OTP_CASES = '''<!doctype html><meta charset="utf-8"><title>Vault code field cases</title>
<template id="cases">
<section data-case="instagram dialog" data-fill="1" data-offer="1">
  <div role="dialog" aria-labelledby="ig-h"><h2 id="ig-h">Two Step Verification</h2><button>닫기</button>
    <span>QA • Instagram</span><h2>내 인증 앱으로 이동</h2>
    <span>회원님이 설정한 2단계 인증 앱(Duo Mobile 또는 Google OTP)에 표시된 이 계정의 6자리 코드를 입력하세요.</span>
    <form><div><div><input data-target id="_r_7_" type="text" dir="ltr" autocomplete="off"></div><label for="_r_7_">코드</label></div></form>
    <label><input type="checkbox" checked> 이 기기를 믿을 수 있는 기기로 설정하고 이후에 이 단계 건너뛰기</label>
    <button disabled>계속</button><button>다른 방법 시도</button></div>
</section>
<section data-case="instagram aria-label only" data-fill="1" data-offer="1">
  <div role="dialog"><h2>Two Step Verification</h2><p>Enter the 6-digit code from your authentication app.</p>
    <form><input data-target aria-label="Code" type="text"></form></div>
</section>
<section data-case="one-time-code" data-fill="1" data-offer="1">
  <form><input data-target autocomplete="one-time-code" inputmode="numeric" maxlength="6"><button>Verify</button></form>
</section>
<section data-case="numeric boxes" data-fill="1" data-offer="1">
  <form><input data-target maxlength="1" inputmode="numeric"><input maxlength="1" inputmode="numeric"><input maxlength="1" inputmode="numeric"><button>Verify</button></form>
</section>
<section data-case="plain boxes in verification step" data-fill="1" data-offer="1">
  <h2>Enter verification code</h2><form><input data-target maxlength="1"><input maxlength="1"><input maxlength="1"><input maxlength="1"><button>Verify</button></form>
</section>
<section data-case="facebook approvals_code" data-fill="1" data-offer="1">
  <form><input data-target type="text" name="approvals_code" id="approvals_code" placeholder="Login code"></form>
</section>
<section data-case="old instagram" data-fill="1" data-offer="1">
  <form><input data-target aria-label="Security Code" maxlength="8" name="verificationCode" type="tel"></form>
</section>
<section data-case="google totpPin" data-fill="1" data-offer="1">
  <form><input data-target type="tel" name="totpPin" id="totpPin" pattern="[0-9 ]*"><input type="text" name="other" hidden></form>
</section>
<section data-case="x enter code" data-fill="1" data-offer="1">
  <div role="dialog"><h1>Enter your verification code</h1><p>Use your code generator app to generate a code and enter it below.</p>
    <label>Enter code<input data-target name="text" inputmode="numeric" autocomplete="on"></label><button>Next</button></div>
</section>
<section data-case="linkedin authenticator step" data-fill="1" data-offer="1">
  <div id="auth-app-div"><h1 class="content__header">인증앱에서 받은 코드 입력하기</h1>
    <form id="two-step-challenge" action="/checkpoint/challenge/verify" method="post"><input name="csrfToken" type="hidden" value="ajax:0">
      <div class="form__content"><input name="challengeId" type="hidden" value="AQ">
        <input data-target class="form__input--text input_verification_pin" name="pin" maxlength="6" pattern="[0-9]*" autocorrect="off" role="textbox" autocomplete="off" aria-label="코드 입력" aria-describedby="phone-pin-error" id="input__phone_verification_pin" aria-required="true" type="tel">
        <div id="phone-pin-error" class="form__label--error hidden__imp"></div>
        <div class="recognized__device"><input name="recognizedDevice" checked id="recognizedDevice" type="checkbox"><label for="recognizedDevice">기기 저장</label></div></div>
      <div class="form__action"><button id="two-step-submit-button" type="submit">번호 전송</button>
        <p>인증앱이나 이전에 인식된 기기가 없으신가요? LinkedIn을 이용하려면 <a href="#">본인 인증</a>을 하세요.</p></div></form></div>
  <div id="recovery-code-div" hidden><h1>8자리 복구 코드 입력</h1>
    <form id="two-step-challenge-recovery-code" action="/checkpoint/challenge/verifyCode" method="post"><input name="recoveryCode" maxlength="8"></form></div>
</section>
<section data-case="linkedin step with a label and no length" data-fill="1" data-offer="1">
  <div><h1>Enter the code from your authenticator app</h1>
    <form id="two-step-challenge" method="post"><input name="csrfToken" type="hidden" value="ajax:0">
      <label for="input__phone_verification_pin">Enter code</label>
      <input data-target name="pin" type="text" autocomplete="off" id="input__phone_verification_pin" required>
      <input name="recognizedDevice" checked type="checkbox"> Remember this device
      <button type="submit">Submit</button><p>No authenticator app? <a href="#">Verify your identity</a></p></form></div>
</section>
<section data-case="phone number to verify" data-fill="0" data-offer="0">
  <h2>Verify your phone number</h2><p>We'll text a 6-digit verification code to this number.</p>
  <form><label>Phone number<input data-target type="tel" id="input__phone_verification_number" name="phoneVerification"></label></form>
</section>
<section data-case="japanese label" data-fill="1" data-offer="1">
  <form><label>確認コード<input data-target type="text"></label></form>
</section>
<section data-case="korean placeholder" data-fill="1" data-offer="1">
  <form><input data-target placeholder="인증번호 6자리"></form>
</section>
<section data-case="chinese placeholder" data-fill="1" data-offer="1">
  <form><input data-target placeholder="请输入验证码"></form>
</section>
<section data-case="german label" data-fill="1" data-offer="1">
  <form><label for="de">Bestätigungscode</label><input id="de" data-target></form>
</section>
<section data-case="sms code" data-fill="1" data-offer="1">
  <form><input data-target name="smsCode"></form>
</section>
<section data-case="generic code alone" data-fill="1" data-offer="0">
  <form><input data-target aria-label="Code"><input name="email" type="email"></form>
</section>
<section data-case="password" data-fill="0" data-offer="0">
  <div role="dialog"><h2>Two-step verification</h2><p>Enter the code</p><form><input data-target type="password"></form></div>
</section>
<section data-case="search" data-fill="0" data-offer="0">
  <form><input data-target name="q" placeholder="Search"></form>
</section>
<section data-case="search type" data-fill="0" data-offer="0">
  <form><input data-target type="search" maxlength="6"></form>
</section>
<section data-case="phone in 2fa setup" data-fill="0" data-offer="0">
  <h2>Set up two-step verification</h2><p>We'll text a 6-digit code to this number.</p>
  <form><label>Phone number<input data-target type="tel" name="phoneNumber" maxlength="11" inputmode="numeric"></label></form>
</section>
<section data-case="phone autocomplete" data-fill="0" data-offer="0">
  <h2>Two-step verification</h2><p>Enter your phone to get a code</p><form><input data-target type="tel" autocomplete="tel"></form>
</section>
<section data-case="bare tel in 2fa setup" data-fill="1" data-offer="1">
  <h2>Two-step verification</h2><p>Enter the 6-digit code</p><form><input data-target type="tel"></form>
</section>
<section data-case="card security code" data-fill="0" data-offer="0">
  <form><label>Card number<input inputmode="numeric" maxlength="19"></label><label>Expiry<input maxlength="5"></label>
    <label>Security code<input data-target inputmode="numeric" maxlength="4" name="securityCode"></label></form>
</section>
<section data-case="card csc autocomplete" data-fill="0" data-offer="0">
  <form><input autocomplete="cc-number"><input data-target autocomplete="cc-csc" maxlength="4" inputmode="numeric"></form>
</section>
<section data-case="korean card cvc" data-fill="0" data-offer="0">
  <form><label>카드 번호<input></label><label>보안코드<input data-target maxlength="3" inputmode="numeric"></label></form>
</section>
<section data-case="postal code" data-fill="0" data-offer="0">
  <form><input data-target name="zip" maxlength="5" inputmode="numeric"></form>
</section>
<section data-case="postal autocomplete" data-fill="0" data-offer="0">
  <form><input data-target autocomplete="postal-code" maxlength="5" inputmode="numeric"></form>
</section>
<section data-case="korean postal" data-fill="0" data-offer="0">
  <form><label>우편번호<input data-target maxlength="5" inputmode="numeric"></label></form>
</section>
<section data-case="promo code" data-fill="0" data-offer="0">
  <form><input data-target name="promoCode" placeholder="Promo code" maxlength="8"></form>
</section>
<section data-case="birth year" data-fill="0" data-offer="0">
  <form><input data-target name="birthYear" maxlength="4" inputmode="numeric"></form>
</section>
<section data-case="captcha" data-fill="0" data-offer="0">
  <form><img alt="" width="100" height="30"><input data-target name="captcha" maxlength="6" placeholder="Enter the code"></form>
</section>
<section data-case="chinese captcha" data-fill="0" data-offer="0">
  <form><input data-target placeholder="图形验证码" maxlength="4"></form>
</section>
<section data-case="recovery code" data-fill="0" data-offer="0">
  <h2>Two-factor recovery</h2><form><input data-target name="recovery_code" aria-label="Recovery code"></form>
</section>
<section data-case="username" data-fill="0" data-offer="0">
  <h2>Sign in</h2><form><input data-target name="username" autocomplete="username"><input type="password"></form>
</section>
<section data-case="username lone after verification" data-fill="0" data-offer="0">
  <h2>Verify it's you</h2><p>Enter your email to get a code</p><form><input data-target name="email" type="text"></form>
</section>
<section data-case="plain text in form" data-fill="0" data-offer="0">
  <form><label>Nickname<input data-target></label></form>
</section>
<section data-case="disabled code" data-fill="1" data-offer="0">
  <form><input data-target autocomplete="one-time-code" disabled></form>
</section>
</template>
<script>
window.qa = {read(isCode, looksLikeCode) {
  const sections = Array.from(document.getElementById('cases').content.querySelectorAll('section'));
  const misread = sections.filter(template => {
    const section = document.body.appendChild(template.cloneNode(true));
    const e = section.querySelector('[data-target]');
    const fill = isCode(e), offer = looksLikeCode(e);
    section.remove();
    return fill !== (section.dataset.fill === '1') || offer !== (section.dataset.offer === '1');
  }).map(section => section.dataset.case);
  return {cases: sections.length, misread};
}};
</script>'''

# Two-factor setup (vault §14). The QR codes are PNGs made with CoreImage's CIQRCodeGenerator, one
# pixel a module, from these made-up addresses; the page draws them large with crisp pixels.
# Setup: otpauth://totp/Yardlet%20QA:person@example.test?secret=JBSWY3DPEHPK3PXP&issuer=Yardlet%20QA
SETUP_QR_PNG = (
    'iVBORw0KGgoAAAANSUhEUgAAACsAAAArCAYAAADhXXHAAAAAAXNSR0IArs4c6QAAADhlWElmTU0AKgAAAAgAAYdpAAQAAAABAAAA'
    'GgAAAAAAAqACAAQAAAABAAAAK6ADAAQAAAABAAAAKwAAAABNFGXCAAAECElEQVRYCdXW4ZITMQwDYMrw/q98VOl9i9YkvfsJmdnK'
    'liU57ZQej4/n+fGfnF+55+PxOF6330vrwutpTn3C6WnDvdNn3ie+ddmQHUIkTD91PNGpW6s2C8qcXPd8kOe6bAbI1MyTbw0dbTDz'
    'PKnx+sbUDp3+NLtdlviEHWpxay2JTp0538TWdM6p/nka7PiEe/pClrrM7GXhZYTvmu6Et0/WspMYT9foIuHUQZp4zRplNran+euT'
    '9Q4bWyjAosxOl8qMfqfzJtofXU7vV78mz9kz9MvfWeHCXBiGV0NcsE9nNf+den0NBATnyfI8jnpeanrNYfy8rcVl3nz6nJ7fvgaG'
    'BHCG6DPPk37WOLg21/KZPTPpg2a3rwEyApdQB/vQzqV8+HiixafvWfocmlf354Lp6ddlLSY01DfStubdIl766edt/lRfP13ChDOk'
    '75m6l4TTt765mdczO4P4II+d12V7wCDETB+zC+Iad34LM5t58c65/Bs+m48O39W43RKXTGhOa3HNL9Hni7zWvZuvXwPiXhRTeIFm'
    'tLB1Uzt7F8Hz4mHmeXpHZrdfg0U8RTl9UX1wF4IPOnMRHsoJ5tCf+GiuXwPikF8dgXRzYXgcTXC3o7NOHprraxDCY0H3qZ25dPa0'
    'O94sWamjCartCJrJuf6ChUC2uQ3h52lO3Tmdi58Z6XuPvjH1ddleZAEuwhzL8EHczmNG1/hKfL3SBWVnkrr767LMhsEZwiwUnrw7'
    '/dSmp+uds16658L1O5smyxf5edFpOM3pGlfQZ2b43ZGXGW/rJnf7ZDPs4A4T0vPdkl7AH1TL0dupNw/i7Lxd1hAKEsBkLrB5syCe'
    'nz44Z+mb617m7bLEhETp1b1Y3bPOCK+n3WF0Hrujkyvj+gsWYhfOYAmjsOmjp9NHj5ve3SxcjvzU1/+60uR0eHoLJm8WXiAt5DGP'
    'hz51H9pw7W/+9jVocwxM+O4T0kGZdd+1CzRHL7ORLpwnGeuyISJgyCA9U3qzHY9rzfSkz7FLvcjny9wls/lvfbJtcCHLMmsOHzTb'
    'zWXC6E+H5nZZZEypPf1p0OAaLaPpvrnUuzdAH5zzcH/9A5uiBO/CLd/NvIEseHemt3eb2ZOcddkmuraol6sFR98e83hpcFBu48zI'
    'LFx71mWFtlk9L9M8n0A9TbAvMZe3LrWc5tt/fQ2aJLYc4iFPY2vD69W0yTCbefrMW39ddppbxAyF9LK+zOT5WiOfFtIGW5/+9msQ'
    '4nSEZ66GPMJ3fS6TpzV9wfD97DJunyzBDueiaHDq4LyMPti61tIswedLc7y3TzakZxr1jOlT+3TwevrTG8rcDIaTk3qe65OdS1rY'
    'YWrYuq77jeyy+WF7U/P05a//Ik7xv9j/BhS4sWnN/IuYAAAAAElFTkSuQmCC'
)

# Export: otpauth-migration://offline?data=… (MigrationPayload) with "QA Export" export-one@example.test
# (key "qa-export-key-one!!!", SHA-1, 6 digits), "QA Second:export-two@example.test" (key
# "qa-export-key-two!!!", SHA-256, 8 digits) and the counter-based "QA Counter" hotp@example.test.
EXPORT_QR_PNG = (
    'iVBORw0KGgoAAAANSUhEUgAAAEcAAABHCAYAAABVsFofAAAAAXNSR0IArs4c6QAAADhlWElmTU0AKgAAAAgAAYdpAAQAAAABAAAA'
    'GgAAAAAAAqACAAQAAAABAAAAR6ADAAQAAAABAAAARwAAAAD3K8DRAAAKoklEQVR4Ae3Z23IbRxIEUMux///LNnOgM0ikeijtuzsC'
    'qKq8VQMBkJT945+v89d/5/gO/C/ojx8/jmTAvHfNey+D6aMzt5Yfb6bhNzd/2rs7aP4khzY7cnZ+oe/n8NebQ/ymXt3p0mEa57Fs'
    'K21whwa3eM/po6NN7Sw8T2rzfIvTtxbGc785IYDp14RLxXUfTw5d+uho4It1Fk28fXga0+PkwFW4bDM+FZe++b8D/O60gTaBcOGZ'
    'Pei6huPjCd/9Zjb/HScjVW9fz52X/rvzR2+O8ARZ6KKN0anNfeeLzmlv9+HNsoK5BywV1vr2p/+T8/G1ErrGXoyzOHNfqPnN61km'
    'fXPJNttjpt9KF7z9q8u8WTvz3J+cBO6DyLJUR2AqXI2mcR68Srd8z/YE40vd/Nbxp9I1Lyd8+n0Ez7k+OW18wZ/PvaAvxof/dL0n'
    'uiDrz+ysrnG+YE+6k37zn3J4u15vThs6rIXdt77x7b0ImWY6Oak0uNbShdN3XU9zcmCZ0+csB8f9+BL8w7jklfD1dOJx6i6Crze6'
    '3hMdTEYwGlzr0js89MHbc5p5canu2dz95jSYvhds39q+VOMuHYwGdprtONXN6Bdy6k/57tZ32F00qeHunzm9hIiZOJpefPLg4+ne'
    'pWSrMmhVfCpN963T9w53b4w/NUfuqYa/flshGVJz4Kn64Band1qDf7pYcBr+1NYn73T4ZHznaY7+lBnM6+u915vTIW0OTryaXiaY'
    'd2de1WVW37tamz5c83p19acd9qXSt7/7y/8luv9F2KS+A4WGK9t9adpwq7mW/fw0/InXLpmnaofamsbSO+6W2T3wZtr7a0WAaHNj'
    '3y3lkbU1y/ty+Kf8xtPTp3bvRS1mxsszd87mZ77/Ql5ji9MLXPyJa333LhxfTjj89i/F6zm+8Ce/F9k56828fvv4eMy//LZyCWGp'
    'LsTkMrjg7WueJvV3x57WyQ62Oxb7bnanzqNPzWku/f21yrACl22TC7b+Mn49tR7felj0tHqcGtwJ5hGMtzFavL2Nb3bn8LX++uQ0'
    'oN+gzL1Q8Ia2RtZimy2jd/B0lUdnjsbBbcW3Nlh0e2C/fK0YnkIad4EOh1kgjwa+OeGDnfy0vLJ4Uvma06+PFt57eVKvN+eJZGYQ'
    'an7yhX/igjubD09tHXwzd6brupp+DbjW950+PjktSh9zDsMp7BKU5mkOvnlPWPDTzvhlRJPjTuoLfT97M0556zenXr6vp/tf5QFz'
    'dpE5dc8VMm+ijNZG16ezcIudZvvUzlxMbjSdxUNPF01jv/ydE2OL14BTLVKjd5HWwPAnLljje5flmrefJrV3Nk7Lf7pTuPu3lSAh'
    'mS3Qdyj904Ll22uHimsPTHWX1O7Dy+l7bhYOLqP96fFX/yW6vlYtaoHFbYTRZU4PjzYH/5p+fo+/dE7r+XlwjTfWGe3pPprf+eWk'
    'yofdn5wQglbYC/U0PXefPJmtdYFoV58ZH89pDp5DJ8MudfGX65154mHyr/8SyNiV0DKXoWk+mDn9avGyaOJprYzGos1p7epw6svx'
    'em7t8j2fdPcP5JAEwvvFwNRwXkQvWc9m8p9wedEsL7d3pe+5fc3x9u72pXe6v98cZFcBfenwHdA97kl/yms/frGe7Ui1Z3kcPvPT'
    'sTPa1X/8zEmARS08Yb2MNpV2+RMeTXu6b7/eHlmpMBqVpjO7p0ulTd+a+/8+NBjR02ld960P3seL+K62Pn1nuPxiux9vz2bC5TV/'
    '8h5/IAthPoXhVOGZ26+XcXpBNLJozV3XH+47zL02Ex6//TS4+7/nhEDGkNMzQ6o+GjN/arD26vnU3UEXPKd1L+R9J1xXPW3mZHZu'
    'axrvffDrzWEQ1uF6htQ8ouUTvDOv2hm0qgxaNfxqepa5+qd7tr5z4g/X2P0zR/hTjamDWycQT9s1+l5O2zndy+RLhZ28OPrfzdF9'
    'd+L/5bdVDJbvgnDB9kXSL994e6LL6fwX8t6dmcfOzlvvcj13VnpeGvnhcvD314owFZkeztRz9zxX+sMTvRqZPlXfl22sY+nV3W9O'
    '9Wh/eppk6NXw9w/kgCsihKfmwLeGay0elrkz4I3R8Jpb4w7h6ILl7ByMVw2W0/Opv79WSPVlfz27YGPRudx6cNGfLttYazffTB+t'
    'XWpz9F3pgkVr5oPz4DPfX6sWMabqm09A4zhYqiVbow3WGSeNzBOXfLuic05YOPex08xnBy38+uQ0GcIszLxmIWrr+6L8+OjTw/uy'
    'MJm08k4+HG3qYqfZrnDdx5/z8cl5Qe9ggakdEN1eMthJA0/N6UvIh70UrxxZNLxmPFxGcNxq3RkfL036PfffOUQJ2H6xhPSCDd1Z'
    'HtwLMafKa629rcc39uTvfHp+nB2n+fpaudguaVy4kK4WtuaENc/fO/S8rUkf/2bQNt69TFk4Prl4+qt+PV3/hI7pZ0t3XaQxGgsi'
    'DA/PjOMzh8tpXP9i3l6zbD5ZjT9pg9PTPFX3aH2w62fOmoj6EsGERJ9+efjm0bY/Gnvo6TLLboxua+fq3dfcVW9P54XD33/nEAh1'
    'ccLwMNrU5jPTqLDoYOnNjUWb85QJj4dfbd/yV+jPp96X3kxjTu7HX8i94KmPqS8UncD0fWhhmfuY1XB74cz45uCpOdE0f4H1RB8d'
    'rVy15Fd7/yrvYAsbi1qoPpW2e8uaw+PMp7p7khPMIx45amMym4OpzblnMI/o7p85wBUKS82JLho62EXWU3QOj5mXRg1Pu1i49QXr'
    'Ez4+j9Y3ttlmevX+WmUJ0EIzM3zn9oZbn5mfPvhJj189bXybKas9cp70+NRky8+cc39yXuP745o54py9yAX+xDeQ1oVS5bQ2PVxe'
    'Kv2Jl823sxy4OTWexmWEC+7R+P0z5xQgjMEc7dOhDa+PL72qjwamT3Xso4mvva2DtwefKkOvxpejXsPPp//r/z64gKDTwuZ6Ufrm'
    'ZMFleXG0Mp7w8LhTlhz5necOKj/Nx985AjqQMLUv0T1NLwkmJ330PKujPfEy1Ghzou2c5aPBn7jwzmbd+Jfx+lwRhOjenGpJeDMt'
    'DH4Jvp7g68U/6fEnX7Cn3Cd98k53tSdVroz7txWCOEEeizHDU0+Yy4RP70RLry7XGjmN0afKDq/HLyYLr0bnyPj4WhGoEW8YI03q'
    'avgso33SyaBPbQ+cv6ueRpYKb932qwmfc/zvOSE2HJaaI+A1vV+M+aRp7pS/vHl3BY/fwcMy66PB058qPW3m42+rNX8Y5uuxF4n3'
    'O6w5ufG4XPtPWjqcypf6dNZL1/eARXt9rU5ki/R9EZjanEuEgwfTq7xq4/rUnM0MhlPtCJfTnsx06XMy06gv5vV8/8w5kRtGs3ii'
    'wvUyS+CtSf+Uwfe72nex47R/c2iDy0jf94Hfb86TIHgfIb2kL9V8+7q3nC+Vr3XpT9onbDN6jicPmPq0L/jHm7PCnQX2kmjMavva'
    'A4eZ19czLUzlVelSo3H0+BNOg1N/+YcnomvM/bAIRgvv2WKcmTc4rn3p4Tx4c+pJ01j38fOmx6We+o9PThtj3pOA1Qjti8ZHq8qi'
    'N28efH1POD991ycPPLXvvXe735wlOgAnSD3h8QV3abXzVoOTl7l9T7ic1rtb1/B9Nps2mg/ua3h/QTvhv/6vfwEcJRQ4Bw7TJwAA'
    'AABJRU5ErkJggg=='
)

VAULT_OTP_SETUP = """<!doctype html><meta charset="utf-8"><title>Vault two-factor setup</title>
<style>img{width:215px;height:215px;image-rendering:pixelated;margin:16px 0}</style>
<h1>Set up two-factor authentication</h1><p>Scan this QR code with your authenticator app.</p>
<img id="qr" alt="QR code" src="data:image/png;base64,""" + SETUP_QR_PNG + """">
<p>Can't scan it? Enter this setup key: JBSW Y3DP EHPK 3PXP</p>
<form id="confirm"><label>Code <input id="code" autocomplete="one-time-code" inputmode="numeric" maxlength="6"></label>
<button>Turn on</button></form>
<script>
// The QR code's key, "Hello!" and DE AD BE EF.
async function expected(offset) {
  const key = await crypto.subtle.importKey('raw', new Uint8Array([72, 101, 108, 108, 111, 33, 222, 173, 190, 239]),
    {name: 'HMAC', hash: 'SHA-1'}, false, ['sign']);
  const counter = Math.floor(Date.now() / 1000 / 30) + offset;
  const message = new ArrayBuffer(8); new DataView(message).setUint32(4, counter);
  const hash = new Uint8Array(await crypto.subtle.sign('HMAC', key, message));
  const o = hash[19] & 15;
  const binary = ((hash[o] & 127) << 24) | (hash[o + 1] << 16) | (hash[o + 2] << 8) | hash[o + 3];
  return String(binary % 1000000).padStart(6, '0');
}
window.qa = {confirmed: null};
document.getElementById('confirm').addEventListener('submit', async e => { e.preventDefault();
  window.qa.confirmed = [await expected(0), await expected(-1)].includes(document.getElementById('code').value); });
</script>"""

# A setup the agent finds (docs/BROWSER_VAULT_DESIGN.md §20): the page has the first code's field, and the QA draws the QR
# code of its test key in, "QA agent key 1" or, with ?second, "QA agent key 2".
VAULT_OTP_AGENT_SETUP = """<!doctype html><meta charset="utf-8"><title>Vault agent two-factor setup</title>
<h1>Set up two-factor authentication</h1><p>Scan this QR code with your authenticator app.</p><div id="qr"></div>
<form id="confirm"><label>Code <input id="code" autocomplete="one-time-code" inputmode="numeric" maxlength="6"></label>
<button>Turn on</button></form>
<script>
const secret = new TextEncoder().encode(location.search.includes('second') ? 'QA agent key 2' : 'QA agent key 1');
async function expected(offset) {
  const key = await crypto.subtle.importKey('raw', secret, {name: 'HMAC', hash: 'SHA-1'}, false, ['sign']);
  const counter = Math.floor(Date.now() / 1000 / 30) + offset;
  const message = new ArrayBuffer(8); new DataView(message).setUint32(4, counter);
  const hash = new Uint8Array(await crypto.subtle.sign('HMAC', key, message));
  const o = hash[19] & 15;
  const binary = ((hash[o] & 127) << 24) | (hash[o + 1] << 16) | (hash[o + 2] << 8) | hash[o + 3];
  return String(binary % 1000000).padStart(6, '0');
}
window.qa = {confirmed: null};
document.getElementById('confirm').addEventListener('submit', async e => { e.preventDefault();
  window.qa.confirmed = [await expected(0), await expected(-1)].includes(document.getElementById('code').value); });
</script>"""

VAULT_OTP_EXPORT = """<!doctype html><meta charset="utf-8"><title>Vault authenticator export</title>
<style>img{width:284px;height:284px;image-rendering:pixelated;margin:16px 0}</style>
<h1>Export accounts</h1><img id="qr" alt="QR code" src="data:image/png;base64,""" + EXPORT_QR_PNG + """">"""

VAULT_REVEAL = '''<!doctype html><meta charset="utf-8"><title>Vault reveal</title>
<style>input{font:28px -apple-system;width:420px;padding:8px}</style>
<form><input id="user" autocomplete="username"><input id="pass" type="password">
<button type="button" id="show" onclick="pass.type = pass.type === 'password' ? 'text' : 'password'">Show</button></form>'''

VAULT_STEP = '''<!doctype html><meta charset="utf-8"><title>Vault first step</title>
<form id="form"><label>Email <input id="user" autocomplete="username"></label><button>Next</button></form>
<script>window.qa = {submitted: null};
document.getElementById('form').addEventListener('submit', e => { e.preventDefault(); window.qa.submitted = user.value; });</script>'''

# window.qa.ok() says whether the new password meets the field's passwordrules, without giving it.
VAULT_SIGNUP = '''<!doctype html><meta charset="utf-8"><title>Vault sign-up</title>
<form id="form" method="post"><label>Email <input id="user" autocomplete="username"></label>
<label>Password <input id="pass" type="password" autocomplete="new-password"
  passwordrules="minlength: 12; maxlength: 18; required: lower; required: upper; required: digit; required: [-!]"></label>
<label>Confirm password <input id="again" type="password" autocomplete="new-password"></label><button id="go">Create account</button></form>
<script>
window.qa = {submitted: null, ok: () => /^[a-zA-Z0-9!-]{12,18}$/.test(pass.value) && /[a-z]/.test(pass.value)
  && /[A-Z]/.test(pass.value) && /[0-9]/.test(pass.value) && /[-!]/.test(pass.value) && pass.value === again.value};
document.getElementById('form').addEventListener('submit', e => { e.preventDefault();
  window.qa.submitted = {user: user.value, ok: window.qa.ok()}; });
// ?slow: the page's own handler of the first input into the password field keeps the page busy for 12 seconds,
// longer than the fill waits for an answer.
if (location.search.includes('slow')) pass.addEventListener('input', () => { const end = Date.now() + 12000;
  while (Date.now() < end); }, {once: true});
</script>'''

VAULT_CHANGE = '''<!doctype html><meta charset="utf-8"><title>Vault password change</title>
<form id="form" method="post"><input id="user" autocomplete="username" value="person@example.test" hidden>
<label>Current password <input id="current" type="password"></label>
<label>New password <input id="fresh" type="password"></label>
<label>Confirm new password <input id="again" type="password"></label><button id="go">Change password</button></form>
<script>
window.qa = {submitted: null};
document.getElementById('form').addEventListener('submit', e => { e.preventDefault();
  window.qa.submitted = {current: current.value, match: fresh.value !== '' && fresh.value === again.value,
    changed: fresh.value !== current.value}; });
</script>'''

# A password change dialog shaped like one that changes it in place: no form and no username field, a close button
# above the fields, and Cancel and Change password as [role=button] elements after them. Change password sends a
# request from the page's script, then empties the fields and shows the dialog's next step without them; with ?fail
# it shows an error and keeps the fields. window.qa.changed says whether the new password and its confirmation
# matched when it was sent.
VAULT_CHANGE_DIALOG = '''<!doctype html><meta charset="utf-8"><title>Vault change dialog</title>
<div role="dialog" id="dialog"><div><div role="button" tabindex="0" id="close" aria-label="Close">&times;</div>
<h2>Change password</h2></div>
<div id="fields"><label>Current password <input id="current" type="password"></label>
<label>New password <input id="fresh" type="password"></label>
<label>Re-type new password <input id="again" type="password"></label><p id="error"></p>
<div role="button" tabindex="0" id="cancel">Cancel</div> <div role="button" tabindex="0" id="go">Change password</div></div></div>
<script>
window.qa = {sent: 0, changed: null};
document.getElementById('go').addEventListener('click', async () => {
  window.qa.sent += 1;
  await fetch(location.pathname + '?sent=' + Date.now(), {cache: 'no-store'});
  if (location.search.includes('fail')) { error.textContent = 'The current password is incorrect.'; return; }
  window.qa.changed = fresh.value !== '' && fresh.value === again.value;
  for (const f of [current, fresh, again]) f.value = '';
  document.getElementById('fields').replaceWith(Object.assign(document.createElement('p'),
    {id: 'done', textContent: 'Your password was changed.'}));
});
for (const id of ['close', 'cancel']) document.getElementById(id).addEventListener('click', () => dialog.remove());
</script>'''

# A password reset dialog shaped like a cloud console's (a React design system's modal): no form and no username field
# (the account's name is only in the heading), radio groups for what to do and how to set the password, one password
# field with autocomplete "on", no name, a generated id and a label and its rules tied by aria-labelledby and
# aria-describedby, a "Show password" checkbox that turns it into a text field and back, two more checkboxes, a "Close
# modal" type=button above, and Cancel and Reset password as formless <button type=submit> elements. Manage console
# access mounts the dialog at the end of the body; Reset password sends a request from the page's script, then removes
# the dialog; Cancel and Close modal remove it. window.qa.reset is the password the request carried.
VAULT_RESET_DIALOG = '''<!doctype html><meta charset="utf-8"><title>qa-member | Console</title>
<header><input type="search" id="search" placeholder="Search" aria-label="Search"></header>
<main><h1>qa-member</h1><button type="submit" id="manage"><span>Manage console access</span></button></main>
<script>
window.qa = {sent: 0, reset: null};
document.getElementById('manage').addEventListener('click', () => {
  const portal = document.createElement('div');
  portal.innerHTML = `<div role="dialog" aria-modal="true" id="dialog" aria-labelledby="title">
<button type="button" id="close" aria-label="Close modal">&times;</button><h2 id="title">Manage console access</h2>
<div role="radiogroup"><label><input type="radio" name="access" value="off"> Disable console access</label>
<label><input type="radio" name="access" value="reset" checked> Reset password</label></div>
<div role="radiogroup"><label><input type="radio" name="kind" value="auto"> Autogenerated password</label>
<label><input type="radio" name="kind" value="custom" checked> Custom password</label></div>
<label id="formField:r1:-label" for="formField:r1:">Console password</label>
<input id="formField:r1:" type="password" autocomplete="on" name="" aria-labelledby="formField:r1:-label"
  aria-describedby="formField:r1:-constraint">
<p id="formField:r1:-constraint">Must be at least 8 characters long. Must include at least three of: uppercase letters,
lowercase letters, numbers and symbols.</p>
<input type="checkbox" id="show" aria-labelledby="show-label formField:r1:-label"><span id="show-label">Show password</span>
<label><input type="checkbox" checked> User must create a new password at next sign-in</label>
<label><input type="checkbox"> Revoke active console sessions</label>
<div><button type="submit" id="cancel"><span>Cancel</span></button>
<button type="submit" id="go"><span>Reset password</span></button></div></div>`;
  document.body.append(portal);
  const field = document.getElementById('formField:r1:');
  document.getElementById('show').addEventListener('change', e => { field.type = e.target.checked ? 'text' : 'password'; });
  document.getElementById('go').addEventListener('click', async () => {
    window.qa.sent += 1;
    const value = field.value;
    await fetch(location.pathname + '?sent=' + Date.now(), {cache: 'no-store'});
    window.qa.reset = value;
    portal.remove();
  });
  for (const id of ['cancel', 'close']) document.getElementById(id).addEventListener('click', () => portal.remove());
});
</script>'''

# The last step of an account recovery: one new password field named so, in a form with no username field.
VAULT_RECOVER = '''<!doctype html><meta charset="utf-8"><title>Vault recovery</title>
<form id="form" method="post"><label>New password <input id="pass" name="password_new" type="password"></label>
<button id="go">Continue</button></form>
<script>
window.qa = {submitted: null};
document.getElementById('form').addEventListener('submit', e => { e.preventDefault(); window.qa.submitted = pass.value !== ''; });
</script>'''

# A sign-in in two steps: /vault/first asks for the email alone and goes on to /vault/second, which asks for the
# password alone (?hidden adds a hidden field marked as the username, as some password steps carry; ?identifier adds a
# hidden email field named `identifier` outside the form, and ?chip an account chip's `data-identifier` beside a hidden
# password field named `email`, both naming the account with other case, as a password step after an account chooser
# does; ?unknown names an account no item holds).
VAULT_FIRST = '''<!doctype html><meta charset="utf-8"><title>Vault first step</title>
<form id="form" action="/vault/second" method="get"><label>Email <input id="user" name="email" type="email"></label>
<button id="next">Next</button></form>'''
VAULT_SECOND = '''<!doctype html><meta charset="utf-8"><title>Vault second step</title>
<form id="form" method="post"><input id="hidden" type="hidden" autocomplete="username" value="hidden@example.test" disabled>
<label>Password <input id="pass" type="password" autocomplete="current-password"></label><button id="go">Sign in</button></form>
<script>
if (location.search.includes('hidden')) document.getElementById('hidden').disabled = false; else document.getElementById('hidden').remove();
const named = {identifier: 'Steps@Example.test', unknown: 'nobody@example.test'}[location.search.slice(1)];
if (named) document.body.insertAdjacentHTML('afterbegin', `<input type="email" name="identifier" value="${named}" hidden>`);
if (location.search === '?chip') document.body.insertAdjacentHTML('afterbegin',
  '<input type="password" name="email" value="qa-chip-not-an-account" style="display:none"><div data-identifier="Decoy@Example.test">Decoy@Example.test</div>');
window.qa = {submitted: null};
document.getElementById('form').addEventListener('submit', e => { e.preventDefault(); window.qa.submitted = pass.value !== ''; });
</script>'''

# A sign-in with an account beside the username, shaped like AWS's IAM user sign-in. window.qa.values() gives the
# account and username fields' values (not the password's).
VAULT_IAM = '''<!doctype html><meta charset="utf-8"><title>Vault IAM sign-in</title>
<form id="form" method="post"><label>Account ID (12 digits) or account alias <input id="account" name="account"></label>
<label>IAM username <input id="username" name="username"></label>
<label>Password <input id="password" name="password" type="password"></label><button id="go">Sign in</button></form>
<script>
window.qa = {submitted: null, values: () => [account.value, username.value]};
document.getElementById('form').addEventListener('submit', e => { e.preventDefault(); window.qa.submitted = password.value !== ''; });
</script>'''

# A business app's sign-in that asks for an organization's ID in a masked field and the organization's password, then
# the person's user ID and password. window.qa.values() gives the four fields' values.
VAULT_ORG = '''<!doctype html><meta charset="utf-8"><title>Vault organization sign-in</title>
<form id="form" method="post">
<label>Organization ID <input id="orgId" name="orgId" type="password"></label>
<label>Organization password <input id="orgPw" name="orgPw" type="password"></label>
<label>User ID <input id="userId" name="userId"></label>
<label>Password <input id="userPw" name="userPw" type="password"></label><button id="go">Sign in</button></form>
<script>
window.qa = {submitted: null, values: () => [orgId, orgPw, userId, userPw].map(e => e.value).join('|')};
document.getElementById('form').addEventListener('submit', e => { e.preventDefault(); window.qa.submitted = true; });
</script>'''

# A password change form for person@example.test whose three password fields say nothing of what they are: no labels,
# names or marks. Only their values tell the new password and its confirmation.
VAULT_PLAIN_CHANGE = '''<!doctype html><meta charset="utf-8"><title>Vault plain change</title>
<form id="form" method="post"><input id="user" value="person@example.test">
<input id="p1" type="password"> <input id="p2" type="password"> <input id="p3" type="password">
<button id="go">Save</button></form>
<script>
window.qa = {submitted: null};
document.getElementById('form').addEventListener('submit', e => { e.preventDefault(); window.qa.submitted = true; });
</script>'''

# A checkout's shipping address, marked with the HTML autocomplete names: name, two street lines, city, postal code, a
# country select and a phone. window.qa.values() gives the fields' values.
VAULT_ADDRESS = '''<!doctype html><meta charset="utf-8"><title>Vault address</title>
<form id="form" method="post">
<label>Full name <input id="fullname" autocomplete="shipping name"></label>
<label>Address <input id="line1" autocomplete="shipping address-line1"></label>
<label>Apartment, suite <input id="line2" autocomplete="shipping address-line2"></label>
<label>City <input id="city" autocomplete="shipping address-level2"></label>
<label>Postal code <input id="zip" autocomplete="shipping postal-code"></label>
<label>Country <select id="country" autocomplete="shipping country"><option value="">Choose</option>
<option value="KR">South Korea</option><option value="US">United States</option></select></label>
<label>Phone <input id="phone" type="tel" autocomplete="shipping tel"></label><button id="go">Continue</button></form>
<script>
window.qa = {submitted: null, values: () => [fullname, line1, line2, city, zip, country, phone].map(e => e.value).join('|')};
document.getElementById('form').addEventListener('submit', e => { e.preventDefault(); window.qa.submitted = true; });
</script>'''

# A card form with no autocomplete names, as many payment pages make one (autocomplete="off" on the number), told by
# its labels and placeholder. Only a card network's published test number goes into it.
VAULT_CARD = '''<!doctype html><meta charset="utf-8"><title>Vault card</title>
<form id="form" method="post">
<label>Name on card <input id="holder"></label>
<label>Card number <input id="number" autocomplete="off" inputmode="numeric"></label>
<label>Expiry <input id="expiry" placeholder="MM / YY"></label>
<label>CVC <input id="cvc" inputmode="numeric" maxlength="4"></label><button id="pay">Pay</button></form>
<script>
window.qa = {submitted: null, values: () => [holder, number, expiry, cvc].map(e => e.value).join('|')};
document.getElementById('form').addEventListener('submit', e => { e.preventDefault(); window.qa.submitted = true; });
</script>'''

ISOLATION = '''<!doctype html><meta charset="utf-8"><title>Isolation</title><h1>Isolation</h1>'''

# Several accounts in one sign-in, as Google keeps them (BrowserHostIsolationQA, docs/BROWSER_SESSION_ISOLATION.md 6). A post to /follow/accounts adds its account to those the
# request's cookies name and starts a new session: qa_accounts lists the accounts, each of qa_s01 to qa_s30 carries
# the session, and qa_seen, which the page reads, changes with it. The page reloads when qa_seen changes, as a Google
# page does when its session changed in another tab.
FOLLOW_ACCOUNTS = """<!doctype html><meta charset="utf-8"><title>Follow accounts</title>
<form method="post" action="/follow/accounts"><input id="user" name="user" autocomplete="username">
<input id="password" name="password" type="password" autocomplete="current-password">
<button id="go" type="submit">Add account</button></form>
<script>
const seen = () => (document.cookie.match(/(?:^|; )qa_seen=([^;]*)/) || [])[1] || '';
const shown = seen();
setInterval(() => { if (seen() !== shown) location.reload(); }, 300);
</script>"""
FOLLOW_SESSION_COOKIES = 30

# A sign-in's cookie check across two sites, the way accounts.google.com checks its cookies before a Google
# Cloud console page opens and answers what it does not expect with /CookieMismatch. /cookie-check/start on
# this server (the console) redirects to the issuer origin (the accounts site, localhost, another site), whose
# /cookie-check/set sets a host-only sign-in cookie and a __Host- one and redirects to /cookie-check/verify there.
# verify reads the Cookie header: "ok" when each sign-in cookie came once, "CookieMismatch" when one is missing or
# came twice, or when the accounts site received the cookie its frame set partitioned under the console.
# /cookie-check/console (on this server) frames the accounts site's /cookie-check/frame, which sets that
# partitioned cookie and an unpartitioned SameSite=None one and reports what the frame can read.
# window.qa.cookieCheck also has the user agent and client hints the accounts site received.
# A sign-in whose cookies the site sets and deletes host-only, as porkbun.com's did when Yardlet's profiles held the
# copy before 2026-10-25's domain cookies of them (docs/BROWSER_SESSION_ISOLATION.md 8). /shapes/login sets a new
# qa_prb host-only and shows "Passwordless login" with a "Show password field" button while the request carries
# qa_npw; the button posts /shapes/show, which deletes qa_npw host-only, and reloads. Its form posts /shapes/verify,
# which reads the first qa_prb of the Cookie header, as PHP does, and goes on to /shapes/account when it is the one
# the server set last, or back to /shapes/login?weird otherwise. window.qa.shapes says what the page received. The
# QA opens these pages as qa.localhost, a host whose domain cookies Chromium keeps (it keeps localhost's host-only).
SHAPES_LOGIN = """<!doctype html><meta charset="utf-8"><title>Shapes sign-in</title>
<form method="post" action="/shapes/verify"><input id="user" name="user" autocomplete="username">FIELD
<button id="go" type="submit">Sign in</button></form><p id="weird">WEIRD</p>
<script>
window.qa = {shapes: STATE};
function showPasswordField() {
  fetch('/shapes/show', {method: 'POST'}).then(response => response.json()).then(() => location.reload());
}
</script>"""
SHAPES_PASSWORDLESS = '<h1>Passwordless login</h1><button id="show" type="button" onclick="showPasswordField()">Show password field</button>'
SHAPES_PASSWORD = '<input id="password" name="password" type="password" autocomplete="current-password">'
SHAPES_ACCOUNT = '<!doctype html><meta charset="utf-8"><title>Shapes account</title><h1>Account</h1>'
shapes_prb = {'last': None}

COOKIE_SIGN_IN = ['qa_signin', '__Host-qa_signin']
COOKIE_CONSOLE = """<!doctype html><meta charset="utf-8"><title>Console</title><h1>Console</h1>
<iframe id="frame" src="ISSUER/cookie-check/frame"></iframe>
<script>window.qa = {}; addEventListener('message', e => { if (e.data && e.data.frame) window.qa.frame = e.data.frame; });</script>"""
COOKIE_FRAME = """<!doctype html><meta charset="utf-8"><title>Accounts frame</title><p>Accounts frame</p>
<script>
(async () => {
  const frame = {cookie: document.cookie};
  try { frame.hasStorageAccess = await document.hasStorageAccess(); } catch (e) { frame.hasStorageAccess = e.name; }
  parent.postMessage({frame}, '*');
})();
</script>"""

VAULT_WEBAUTHN = '''<!doctype html><meta charset="utf-8"><title>Vault WebAuthn</title><h1>WebAuthn</h1>'''

PASSKEY = '''<!doctype html><meta charset="utf-8"><title>Passkey</title>
<style>input{font:20px -apple-system;width:320px;padding:6px;margin:8px}</style>
<form id="form"><input id="user" autocomplete="username webauthn" placeholder="Email">
<input id="pass" type="password" autocomplete="current-password"><button>Sign in</button></form>
<script>
// The passkey requests sites make, for a person with no passkey for this site anywhere:
// window.passkey(kind) starts one, window.qa.passkey says how it ended ('pending' until then)
// and window.qa.abort() ends it.
const bytes = n => crypto.getRandomValues(new Uint8Array(n));
const rp = { name: 'Yardlet QA', id: 'localhost' };
const params = [{ type: 'public-key', alg: -7 }, { type: 'public-key', alg: -257 }];
const user = () => ({ id: bytes(16), name: 'qa@localhost', displayName: 'Yardlet QA' });
const requests = {
  // The sign-in field's passkey autofill, which most sign-in pages start on load.
  conditionalGet: () => ({ mediation: 'conditional',
    publicKey: { challenge: bytes(32), rpId: 'localhost', userVerification: 'preferred' } }),
  // "Sign in with a passkey": any passkey for the site, wherever it is.
  discoverableGet: () => ({
    publicKey: { challenge: bytes(32), rpId: 'localhost', userVerification: 'preferred', timeout: 120000 } }),
  // Facebook's "face, fingerprint or screen lock" step: a passkey on this device only.
  getPlatformOnly: () => ({ publicKey: { challenge: bytes(32), rpId: 'localhost',
    allowCredentials: [{ type: 'public-key', id: bytes(16), transports: ['internal'] }],
    userVerification: 'required', hints: ['client-device'], timeout: 120000 } }),
  // A sign-in for an account the site knows, as Google's passkey step after the email: the
  // account's passkeys, listed in window.qa.allow ({id: base64, transports}).
  getAllowed: () => ({ publicKey: { challenge: bytes(32), rpId: 'localhost', userVerification: 'required', timeout: 120000,
    allowCredentials: window.qa.allow.map(c => ({ type: 'public-key', transports: c.transports,
      id: Uint8Array.from(atob(c.id), ch => ch.charCodeAt(0)) })) } }),
  // "Create a passkey" as most sites ask for it: no attachment named.
  createAny: () => ({ publicKey: { challenge: bytes(32), rp, user: user(), pubKeyCredParams: params,
    authenticatorSelection: { residentKey: 'preferred', userVerification: 'preferred' }, timeout: 60000 } }),
  // A passkey on this device only.
  createPlatform: () => ({ publicKey: { challenge: bytes(32), rp, user: user(), pubKeyCredParams: params,
    hints: ['client-device'], timeout: 120000,
    authenticatorSelection: { authenticatorAttachment: 'platform', residentKey: 'required', userVerification: 'required' } } }),
};
window.qa = { passkey: 'idle', controller: null, allow: [] };
window.qa.abort = () => { window.qa.controller && window.qa.controller.abort(); return 'ok'; };
window.passkey = kind => {
  window.qa.controller = new AbortController();
  window.qa.passkey = 'pending';
  const options = { ...requests[kind](), signal: window.qa.controller.signal };
  const call = kind.startsWith('create') ? navigator.credentials.create(options) : navigator.credentials.get(options);
  call.then(() => { window.qa.passkey = 'resolved'; }, e => { window.qa.passkey = e.name + ': ' + e.message; });
  return 'started';
};
</script>'''

# A card checkout and the card issuer's check (3-D Secure) a payment may need. The merchant is this
# server at 127.0.0.1 (MERCHANT); the issuer answers on the second port as localhost (ISSUER), another
# site. Fixed positions let the QA click inside the issuer's frame.
CHECKOUT = '''<!doctype html><meta charset="utf-8"><title>Checkout</title>
<style>body{font:14px -apple-system,system-ui;margin:12px}label{display:inline-block;margin:2px 4px}
input{font:inherit;padding:2px;width:140px;display:block}</style>
<h1>Checkout</h1>
<form id="pay" method="post" action="/checkout/done">
<label>Name on card <input id="cc-name" name="name" autocomplete="cc-name"></label>
<label>Card number <input id="cc-number" name="number" autocomplete="cc-number" inputmode="numeric"></label>
<label>Month <input id="cc-exp-month" name="month" autocomplete="cc-exp-month"></label>
<label>Year <input id="cc-exp-year" name="year" autocomplete="cc-exp-year"></label>
<label>Security code <input id="cc-csc" name="csc" autocomplete="cc-csc"></label>
<button id="pay-button" type="submit">Pay</button>
</form>'''

PAID = '''<!doctype html><meta charset="utf-8"><title>Paid</title><h1>Paid</h1>'''

# A shipping address, complete enough for Chromium to offer saving it, short enough to fit a small panel.
CHECKOUT_ADDRESS = '''<!doctype html><meta charset="utf-8"><title>Checkout address</title>
<style>body{font:14px -apple-system,system-ui;margin:12px}label{display:inline-block;margin:2px 4px}
input{font:inherit;padding:2px;width:140px;display:block}</style>
<form method="post" action="/checkout/shipped">
<label>Full name <input id="name" name="name" autocomplete="name"></label>
<label>Address <input id="street" name="street" autocomplete="address-line1"></label>
<label>City <input id="city" name="city" autocomplete="address-level2"></label>
<label>State <input id="state" name="state" autocomplete="address-level1"></label>
<label>ZIP code <input id="zip" name="zip" autocomplete="postal-code"></label>
<label>Country <input id="country" name="country" autocomplete="country"></label>
<label>Phone <input id="phone" name="phone" autocomplete="tel"></label>
<button id="ship" type="submit">Ship here</button>
</form>'''

# 3-D Secure 2 in frames, as Stripe runs it: a hidden frame posts the browser's details to the issuer
# (the method URL) and the issuer posts back to the merchant; then the challenge opens in a visible
# frame by a form post, and the issuer's answer posts back to the merchant, whose page tells the
# checkout by postMessage.
CHECKOUT_FRAME = '''<!doctype html><meta charset="utf-8"><title>Checkout frame</title>
<style>body{margin:0;font:16px -apple-system}h1{margin:12px;font-size:20px}
#challenge{position:absolute;left:0;top:60px;width:400px;height:300px;border:1px solid #999}</style>
<h1>Card check</h1>
<iframe name="method" style="display:none"></iframe>
<form id="method-form" method="post" action="ISSUER/acs/method" target="method">
<input type="hidden" name="threeDSMethodData" value="qa"></form>
<iframe name="challenge" id="challenge"></iframe>
<form id="challenge-form" method="post" action="ISSUER/acs/challenge" target="challenge">
<input type="hidden" name="creq" value="qa"><input type="hidden" name="return" value="MERCHANT/checkout/complete"></form>
<script>
window.qa = {messages: []};
addEventListener('message', e => {
  window.qa.messages.push(e.origin + ' ' + JSON.stringify(e.data));
  if (e.data && e.data.step === 'method') { window.qa.challenge = 'loading'; document.getElementById('challenge-form').submit(); }
  if (e.data && e.data.step === 'challenge') { window.qa.result = e.data.result; document.title = 'Checkout frame done'; }
});
document.getElementById('challenge').onload = () => { if (window.qa.challenge === 'loading') window.qa.challenge = 'loaded'; };
document.getElementById('method-form').submit();
</script>'''

# 3-D Secure 1 by redirect: the whole page posts to the issuer, and the issuer's page posts back to the
# merchant's TermUrl.
CHECKOUT_REDIRECT = '''<!doctype html><meta charset="utf-8"><title>Checkout redirect</title>
<style>body{margin:0;font:16px -apple-system}#go{position:absolute;left:20px;top:20px;width:240px;height:40px}</style>
<form method="post" action="ISSUER/acs/challenge">
<input type="hidden" name="PaReq" value="qa"><input type="hidden" name="return" value="MERCHANT/checkout/return">
<button id="go">Continue to your bank</button></form>'''

# The issuer's check in a new window that answers the page that opened it, as some issuers, PayPal and
# sign-in popups do.
CHECKOUT_POPUP = '''<!doctype html><meta charset="utf-8"><title>Checkout popup</title>
<style>body{margin:0;font:16px -apple-system}#open{position:absolute;left:20px;top:20px;width:240px;height:40px}</style>
<button id="open">Check with your bank</button>
<script>
window.qa = {messages: []};
addEventListener('message', e => {
  window.qa.messages.push(e.origin + ' ' + JSON.stringify(e.data));
  if (e.data && e.data.step === 'popup') { window.qa.result = e.data.result; document.title = 'Checkout popup done'; }
});
document.getElementById('open').onclick = () => {
  window.qa.opened = !!window.open('ISSUER/acs/popup', 'issuer', 'popup,width=420,height=560');
};
</script>'''

# Popup activation and opener preservation. Only loopback pages are involved.
POPUPS = '''<!doctype html><meta charset="utf-8"><title>Popup QA</title>
<style>body{font:16px -apple-system;margin:20px}button{display:block;margin:12px 0;width:240px;height:40px}iframe{width:300px;height:100px}</style>
<h1>Popup QA</h1><button id="fetch">Open after fetch</button><button id="timer">Open after one second</button>
<button id="expired">Open after six seconds</button><iframe id="frame" src="ISSUER/popups/frame"></iframe>
<script>
window.qa = {attempts:[], replies:[], openHookCalls:0};
window.openQA = function(kind, features = 'popup,width=420,height=560') {
  const active = navigator.userActivation.isActive;
  const popup = window.open('ISSUER/popups/reply?kind=' + kind, '_blank', features);
  window.qa.attempts.push({kind, active, returned:!!popup});
};
addEventListener('message', e => {
  if (e.origin !== 'ISSUER' || !e.data || !e.data.popupQA) return;
  window.qa.replies.push(e.data.kind);
});
document.querySelector('#fetch').onclick = async () => { await fetch('/second'); openQA('fetch'); };
document.querySelector('#timer').onclick = () => setTimeout(() => openQA('timer'), 1000);
document.querySelector('#expired').onclick = () => setTimeout(() => openQA('expired'), 6000);
</script>'''

POPUPS_FRAME = '''<!doctype html><meta charset="utf-8"><title>Popup frame</title>
<style>body{margin:0}button{position:absolute;left:20px;top:20px;width:240px;height:40px}</style>
<button id="open">Open from issuer frame</button><script>
document.querySelector('#open').onclick = async () => {
  await fetch('/second');
  window.open('/popups/reply?kind=frame', '_blank', 'popup,width=420,height=560');
};
addEventListener('message', e => {
  if (e.origin === 'MERCHANT' && e.data && e.data.openBlockedPopup) {
    window.open('/popups/reply?kind=' + e.data.openBlockedPopup, '_blank', 'popup');
  }
  if (e.origin === location.origin && e.data && e.data.popupQA) parent.postMessage(e.data, 'MERCHANT');
});
</script>'''

POPUPS_REPLY = '''<!doctype html><meta charset="utf-8"><title>Popup reply</title><h1>Popup reply</h1>
<script>
const kind = new URL(location.href).searchParams.get('kind');
if (window.opener) {
  window.opener.postMessage({popupQA:true, kind}, kind === 'frame' ? 'ISSUER' : 'MERCHANT');
  document.title = 'Popup has opener';
} else document.title = 'Popup has no opener';
</script>'''

# A wallet button (Google Pay, Apple Pay, Secure Payment Confirmation) starts the Payment Request API, whose
# sheet is Chrome's. Opened at localhost, a valid relying party for Secure Payment Confirmation; no credential
# matches, as for a card never enrolled. window.qa.request.abort() ends a request still open. As on a real
# checkout, the button shows only where the browser has the API (Yardlet's hides it, as the Claude app's does).
CHECKOUT_WALLET = '''<!doctype html><meta charset="utf-8"><title>Checkout wallet</title>
<style>body{margin:0;font:16px -apple-system}#pay{position:absolute;left:20px;top:20px;width:240px;height:40px}</style>
<button id="pay">Pay with a wallet</button>
<script>
window.qa = {api: typeof PaymentRequest, state: 'idle'};
document.getElementById('pay').hidden = typeof PaymentRequest === 'undefined';
document.getElementById('pay').onclick = async () => {
  window.qa.state = 'started';
  try {
    const request = new PaymentRequest([{supportedMethods: 'secure-payment-confirmation', data: {
      credentialIds: [new Uint8Array(16)], challenge: new Uint8Array(16), rpId: location.hostname, timeout: 60000,
      instrument: {displayName: 'Yardlet QA card', icon: location.origin + '/icon-blue.png'}, payeeName: 'Yardlet QA'}}],
      {total: {label: 'Total', amount: {currency: 'USD', value: '1.00'}}});
    window.qa.request = request;
    const response = await request.show();
    window.qa.state = 'paid';
    await response.complete('success');
  } catch (e) {
    window.qa.state = e.name + ': ' + e.message;
  }
};
</script>'''

ISSUER_POPUP = '''<!doctype html><meta charset="utf-8"><title>Issuer popup</title><h1>Issuer</h1>
<script>
if (window.opener) {
  window.opener.postMessage({step: 'popup', result: 'authenticated'}, 'MERCHANT');
  setTimeout(() => window.close(), 300);
} else {
  document.title = 'Issuer popup without opener';
}
</script>'''

ISSUER_CHALLENGE = '''<!doctype html><meta charset="utf-8"><title>Issuer check</title>
<style>body{margin:0;font:16px -apple-system}#confirm{position:absolute;left:20px;top:20px;width:200px;height:40px}</style>
<form method="post" action="/acs/verify"><input type="hidden" name="return" value="RETURN">
<button id="confirm">Confirm</button></form>'''


def auto_post(action, fields):
    """A page that posts `fields` to `action` as it loads, as issuers and 3-D Secure servers answer."""
    inputs = ''.join('<input type="hidden" name="%s" value="%s">' % (html.escape(name), html.escape(value))
                     for name, value in fields.items())
    return ('<!doctype html><meta charset="utf-8"><title>Posting</title><form method="post" action="%s">%s</form>'
            '<script>document.forms[0].submit()</script>' % (html.escape(action), inputs))


# What ordinary sites ask of a browser beyond showing pages: window.compat(kind) starts one request and
# window.qa.compat[kind] says how it ended ('pending' until then). TLS_ORIGIN and FRAME_ORIGIN are filled in
# per request: the HTTPS port with a self-signed certificate, and this server as localhost (another site).
COMPAT = """<!doctype html><meta charset="utf-8"><title>Compat</title>
<style>#apps a{display:inline-block;margin:0 6px 0 0;padding:6px 10px;border:1px solid #999}</style>
<h1>Compat</h1>
<p id="apps"><a id="mailto" href="mailto:qa@example.com">Mail</a><a id="mailto-blank" href="mailto:qa-blank@example.com"
target="_blank">Mail in a new tab</a><a id="tel" href="tel:+15555550100">Call</a><a id="no-app"
href="yardlet-qa-no-app:test">No app</a><button id="wallet" hidden>Pay with a wallet</button></p>
<p><input id="multi" type="file" multiple> <input id="dir" type="file" webkitdirectory></p>
<iframe id="frame" style="width:320px;height:60px"></iframe>
<script>
window.qa = {compat: {}, tls: 'TLS_ORIGIN', frameOrigin: 'FRAME_ORIGIN'};
const settle = (kind, promise) => {
  window.qa.compat[kind] = 'pending';
  Promise.resolve(promise).then(v => { window.qa.compat[kind] = 'resolved ' + v; },
                                e => { window.qa.compat[kind] = (e && e.name || 'error') + ': ' + (e && e.message || e); });
  return 'started';
};
const save = (href, name, target) => {
  const a = document.createElement('a');
  a.href = href;
  if (name) a.download = name;
  if (target) a.target = target;
  document.body.append(a);
  a.click();
  a.remove();
};
addEventListener('message', e => { if (e.data && e.data.frame) window.qa.compat.frame = JSON.stringify(e.data.frame); });
const requests = {
  permissionStates: async () => {
    const names = ['geolocation', 'notifications', 'camera', 'microphone', 'clipboard-read', 'clipboard-write',
                   'storage-access', 'local-fonts', 'window-management'];
    const states = [];
    for (const name of names) {
      try { states.push(name + '=' + (await navigator.permissions.query({name})).state); }
      catch (e) { states.push(name + '=' + e.name); }
    }
    return 'Notification.permission=' + Notification.permission + ' ' + states.join(' ');
  },
  notification: () => Notification.requestPermission(),
  geolocation: () => new Promise((resolve, reject) => navigator.geolocation.getCurrentPosition(
      () => resolve('position'), e => reject({name: 'GeolocationPositionError', message: e.code + ' ' + e.message}),
      {timeout: 2000, maximumAge: Infinity})),
  clipboardRead: () => navigator.clipboard.readText().then(text => 'text of ' + text.length + ' characters'),
  blobDownload: () => { save(URL.createObjectURL(new Blob(['a,b\\n1,2\\n'], {type: 'text/csv'})), 'qa-blob.csv'); return 'clicked'; },
  dataDownload: () => { save('data:text/plain;charset=utf-8,Yardlet%20QA', 'qa-data.txt'); return 'clicked'; },
  twoDownloads: () => { save('/download?name=qa-multi-1.txt', 'qa-multi-1.txt'); save('/download?name=qa-multi-2.txt', 'qa-multi-2.txt'); return 'clicked'; },
  blankDownload: () => { save('/download?name=qa-blank.txt', null, '_blank'); return 'clicked'; },
  popupWithoutGesture: () => { const opened = window.open('/second?popup'); return opened ? 'opened' : 'null'; },
  fullscreen: async () => {
    const before = innerWidth + 'x' + innerHeight;
    await document.documentElement.requestFullscreen();
    const during = !!document.fullscreenElement + ' ' + innerWidth + 'x' + innerHeight;
    await document.exitFullscreen();
    return before + ' -> ' + during;
  },
  openFilePicker: () => showOpenFilePicker().then(handles => handles.length + ' handles'),
  saveFilePicker: () => showSaveFilePicker({suggestedName: 'qa-save.txt'}).then(handle => handle.name),
  directoryPicker: () => showDirectoryPicker().then(handle => handle.name),
  multipleInput: () => { document.getElementById('multi').click(); return 'clicked'; },
  directoryInput: () => { document.getElementById('dir').click(); return 'clicked'; },
  thirdPartyFrame: () => { document.getElementById('frame').src = window.qa.frameOrigin + '/compat/frame'; return 'loading'; },
  features: () => ['IdentityCredential', 'PaymentRequest', 'showOpenFilePicker', 'Notification', 'PublicKeyCredential']
      .map(name => name + '=' + (name in window)).join(' ') + ' share=' + ('share' in navigator),
  // Camera and microphone: the QA blocks each in the panel's bar, before a grant could reach macOS.
  camera: () => navigator.mediaDevices.getUserMedia({video: true}).then(s => { s.getTracks().forEach(t => t.stop()); return 'stream'; }),
  microphone: () => navigator.mediaDevices.getUserMedia({audio: true}).then(s => { s.getTracks().forEach(t => t.stop()); return 'stream'; }),
  // A wallet button, shown as sites show theirs: only where the Payment Request API is there.
  walletButton: () => document.getElementById('wallet').hidden ? 'hidden' : 'shown',
};
// As a checkout does, the page shows its wallet button only when the browser has the Payment Request API.
document.getElementById('wallet').hidden = !('PaymentRequest' in window);
window.compat = kind => settle(kind, Promise.resolve().then(requests[kind]));
</script>"""

# The cross-site frame: sets a SameSite=None cookie, asks its own server which cookies came back, and
# tells the page what storage it has.
COMPAT_FRAME = """<!doctype html><meta charset="utf-8"><title>Frame</title><p>Cross-site frame</p>
<script>
(async () => {
  const frame = {};
  try {
    document.cookie = 'thirdparty=1; SameSite=None; Secure; Path=/; Max-Age=600';
    frame.cookie = document.cookie;
    frame.echoed = await (await fetch('/compat/echo', {credentials: 'include'})).text();
  } catch (e) { frame.cookieError = e.name; }
  try { localStorage.setItem('qa', '1'); frame.localStorage = localStorage.getItem('qa'); } catch (e) { frame.localStorage = e.name; }
  try { frame.hasStorageAccess = await document.hasStorageAccess(); } catch (e) { frame.hasStorageAccess = e.name; }
  parent.postMessage({frame}, '*');
})();
</script>"""

AUTHORIZED = '<!doctype html><meta charset="utf-8"><title>Authorized</title><h1>Signed in with HTTP authentication</h1>'
UNAUTHORIZED = '<!doctype html><meta charset="utf-8"><title>Unauthorized</title><h1>401 Unauthorized</h1>'


def one_page_pdf():
    """A valid one-page PDF that says "Yardlet QA PDF"."""
    content = b'BT /F1 24 Tf 72 720 Td (Yardlet QA PDF) Tj ET'
    objects = [b'<< /Type /Catalog /Pages 2 0 R >>',
               b'<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
               b'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R '
               b'/Resources << /Font << /F1 5 0 R >> >> >>',
               b'<< /Length %d >>\nstream\n' % len(content) + content + b'\nendstream',
               b'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>']
    out = bytearray(b'%PDF-1.4\n')
    offsets = []
    for number, body in enumerate(objects, 1):
        offsets.append(len(out))
        out += b'%d 0 obj\n' % number + body + b'\nendobj\n'
    xref = len(out)
    out += b'xref\n0 %d\n0000000000 65535 f \n' % (len(objects) + 1)
    out += b''.join(b'%010d 00000 n \n' % offset for offset in offsets)
    out += b'trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n' % (len(objects) + 1, xref)
    return bytes(out)


PDF = one_page_pdf()

# Screen size checks: what the page sees of its viewport, device and color scheme, and a tap target near the
# bottom right of a phone's screen whose clicks (and their pointer type) the page counts.
VIEWPORT = '''<!doctype html>
<html><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Viewport</title>
<style>
  body { margin: 0; font: 16px -apple-system, sans-serif; background: white; color: black; }
  @media (prefers-color-scheme: dark) { body { background: rgb(20, 20, 20); color: white; } }
  #target { position: absolute; left: 255px; top: 700px; width: 100px; height: 60px; }
</style>
<h1>Viewport</h1>
<button id="target">Tap target</button>
<script>
  window.qa = {clicks: 0, pointerTypes: []};
  window.qa.read = () => ({width: innerWidth, height: innerHeight, ratio: devicePixelRatio,
    coarse: matchMedia('(pointer: coarse)').matches, touch: 'ontouchstart' in window, touchPoints: navigator.maxTouchPoints,
    dark: matchMedia('(prefers-color-scheme: dark)').matches, userAgent: navigator.userAgent,
    mobile: !!(navigator.userAgentData && navigator.userAgentData.mobile)});
  document.getElementById('target').addEventListener('click', () => window.qa.clicks++);
  addEventListener('pointerdown', event => window.qa.pointerTypes.push(event.pointerType));
</script>
</html>'''

# Resizing the panel: a page laid out for its width, with a red edge on its right that a frame shows where the page
# ends, its width in large type and its columns by width. `?heavy=1` adds cards of text to lay out again each time.
RESPONSIVE = '''<!doctype html>
<html><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Responsive</title>
<style>
  body { margin: 0; font: 16px -apple-system, sans-serif; background: white; color: black; }
  #edge { position: fixed; top: 0; bottom: 0; right: 0; width: 4px; background: rgb(255, 0, 0); }
  #width { font-size: 40px; margin: 16px; }
  #cards { display: grid; gap: 8px; margin: 16px; grid-template-columns: 1fr; }
  @media (min-width: 480px) { #cards { grid-template-columns: 1fr 1fr; } }
  @media (min-width: 720px) { #cards { grid-template-columns: 1fr 1fr 1fr; } }
  .card { min-height: 60px; padding: 8px; background: rgb(0, 90, 200); color: white; }
</style>
<div id="edge"></div>
<div id="width"></div>
<div id="cards"></div>
<script>
  window.qa = {resizes: 0, columns: () => getComputedStyle(document.getElementById('cards')).gridTemplateColumns.split(' ').length};
  const heavy = location.search.includes('heavy');
  const text = 'A card whose words wrap again at every width the panel takes. ';
  document.getElementById('cards').innerHTML = Array.from({length: heavy ? 3000 : 6},
    (_, i) => `<div class="card">${i} ${heavy ? text.repeat(1 + i % 4) : ''}</div>`).join('');
  const show = () => { document.getElementById('width').textContent = innerWidth + ' px'; };
  addEventListener('resize', () => { window.qa.resizes++; show(); });
  show();
</script>
</html>'''

# Page reading across frames and shadow roots: an open and a closed shadow root, a frame from this site and one
# from another (ISSUER, which in turn holds a frame from this site again). Each control reports to the top page,
# which counts in window.qa what reached it.
FRAMES = '''<!doctype html><meta charset="utf-8"><title>Frames</title>
<style>body{font:16px -apple-system,sans-serif;margin:16px} iframe{display:block;margin:12px 0;border:1px solid #888}</style>
<h1>Frames</h1>
<div id="open-host"></div>
<div id="closed-host"></div>
<iframe id="same" title="Same site frame" src="/frames/inner" style="width:420px;height:90px"></iframe>
<iframe id="cross" title="Card frame" src="ISSUER/frames/cross" style="width:460px;height:230px;margin-left:40px"></iframe>
<script>
  window.qa = {loaded: [], same: 0, cross: 0, nested: 0, shadow: 0, closed: 0, crossValue: '', shadowValue: ''};
  addEventListener('message', event => {
    const data = event.data || {};
    if (data.loaded) window.qa.loaded.push(data.loaded);
    if (data.clicked) window.qa[data.clicked]++;
    if (data.value !== undefined) window.qa.crossValue = data.value;
  });
  const open = document.getElementById('open-host').attachShadow({mode: 'open'});
  open.innerHTML = '<button id="shadow-button">Shadow button</button> <input aria-label="Shadow field">';
  open.getElementById('shadow-button').addEventListener('click', () => window.qa.shadow++);
  open.querySelector('input').addEventListener('input', event => window.qa.shadowValue = event.target.value);
  const closed = document.getElementById('closed-host').attachShadow({mode: 'closed'});
  closed.innerHTML = '<button>Closed shadow button</button>';
  closed.querySelector('button').addEventListener('click', () => window.qa.closed++);
</script>'''

FRAMES_INNER = '''<!doctype html><meta charset="utf-8"><title>Same site frame</title>
<body style="margin:8px;font:16px -apple-system,sans-serif">
<button onclick="top.postMessage({clicked: 'same'}, '*')">Same-origin button</button>
<script>top.postMessage({loaded: 'same'}, '*')</script></body>'''

FRAMES_CROSS = '''<!doctype html><meta charset="utf-8"><title>Card frame</title>
<body style="margin:12px;font:16px -apple-system,sans-serif">
<button onclick="top.postMessage({clicked: 'cross'}, '*')">Cross-site button</button>
<input aria-label="Card number" oninput="top.postMessage({value: this.value}, '*')">
<iframe title="Nested frame" src="MERCHANT/frames/nested" style="display:block;width:300px;height:70px;margin-top:10px"></iframe>
<script>top.postMessage({loaded: 'cross'}, '*')</script></body>'''

# A page whose frame from another site has a beforeunload handler and then never lets its main thread go: a
# navigation of the page waits for that frame's beforeunload, which Chromium does not give up on while DevTools is
# attached, as Yardlet always is.
STUCK_UNLOAD = '''<!doctype html><meta charset="utf-8"><title>Stuck unload</title><h1>Stuck unload</h1>
<iframe title="Stuck frame" src="ISSUER/navigate/stuck-frame" style="width:300px;height:80px"></iframe>'''

STUCK_FRAME = '''<!doctype html><meta charset="utf-8"><title>Stuck frame</title><body>Stuck frame
<script>addEventListener('beforeunload', () => {}); setTimeout(() => { for (;;) {} }, 300);</script></body>'''

FRAMES_NESTED = '''<!doctype html><meta charset="utf-8"><title>Nested frame</title>
<body style="margin:8px;font:16px -apple-system,sans-serif">
<button onclick="top.postMessage({clicked: 'nested'}, '*')">Nested button</button>
<script>top.postMessage({loaded: 'nested'}, '*')</script></body>'''

# A step only the person can take: a check the page passes once its button is pressed, after which the page
# says "Verified".
PERSON_CHECK = '''<!doctype html><meta charset="utf-8"><title>Handoff</title>
<body style="font:16px -apple-system,sans-serif;margin:24px">
<h1>Are you a person?</h1><p id="state">Waiting for verification</p>
<button id="human" onclick="document.getElementById('state').textContent = 'Verified'">I am a person</button></body>'''


def icon_png(color):
    """A 32-pixel page icon: a rounded square of one color with a white bar, for the side panel's tabs."""
    import struct, zlib
    size = 32
    rows = []
    for y in range(size):
        row = bytearray([0])
        for x in range(size):
            corner = min(x, size - 1 - x) + min(y, size - 1 - y) < 5
            bar = 9 <= y <= 13 and 7 <= x <= 24
            row += bytes((0, 0, 0, 0)) if corner else bytes((255, 255, 255, 255)) if bar else bytes(color + (255,))
        rows.append(bytes(row))
    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data) & 0xffffffff)
    header = struct.pack('>IIBBBBB', size, size, 8, 6, 0, 0, 0)
    return b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', header) + chunk(b'IDAT', zlib.compress(b''.join(rows))) + chunk(b'IEND', b'')


# The memory saver's pages (BROWSER_HOST section 3, "Memory saver"): a page that holds memory in its renderer, with a
# frame from another site that holds some in its own; a page that plays sound once started; a form; a page whose
# policy allows no script of its own; and the next page of a history.
SAVER_PAGE = """<!doctype html><meta charset="utf-8"><title>Saver NUMBER</title><link rel="icon" href="/icon-green.png">
<h1>Saver page NUMBER</h1><iframe title="Other site" src="ISSUER/saver/frame" style="width:300px;height:80px"></iframe>
<script>window.held = Array.from({length: 40}, (_, i) => new Float64Array(250000).fill(i));</script>"""
SAVER_FRAME = """<!doctype html><meta charset="utf-8"><title>Saver frame</title><p>Another site's frame
<script>window.held = Array.from({length: 16}, (_, i) => new Float64Array(250000).fill(i));</script>"""
SAVER_MEDIA = """<!doctype html><meta charset="utf-8"><title>Saver media</title><h1>Sound</h1><audio id="tone" loop></audio>
<script>
function start() {
  const rate = 8000, samples = rate, data = new DataView(new ArrayBuffer(44 + samples * 2));
  const text = (offset, value) => [...value].forEach((c, i) => data.setUint8(offset + i, c.charCodeAt(0)));
  text(0, 'RIFF'); data.setUint32(4, 36 + samples * 2, true); text(8, 'WAVEfmt '); data.setUint32(16, 16, true);
  data.setUint16(20, 1, true); data.setUint16(22, 1, true); data.setUint32(24, rate, true); data.setUint32(28, rate * 2, true);
  data.setUint16(32, 2, true); data.setUint16(34, 16, true); text(36, 'data'); data.setUint32(40, samples * 2, true);
  for (let i = 0; i < samples; i++) data.setInt16(44 + i * 2, Math.sin(i / rate * 2 * Math.PI * 440) * 800, true);
  const tone = document.getElementById('tone');
  tone.src = URL.createObjectURL(new Blob([data.buffer], {type: 'audio/wav'}));
  return tone.play().then(() => 'playing', error => String(error));
}
</script>"""
SAVER_FORM = """<!doctype html><meta charset="utf-8"><title>Saver form</title><h1>Form</h1>
<label>Name <input id="name" value=""></label>"""
SAVER_CSP = """<!doctype html><meta charset="utf-8"><title>Saver CSP</title><h1>No script of its own</h1>"""
SAVER_NEXT = """<!doctype html><meta charset="utf-8"><title>Saver next</title><h1>Next page</h1>"""
# A still page striped edge to edge on a white page, so a panel that shows nothing (white) and one that shows the page
# differ in any pixel (BrowserHostIdleReturnQA). Chromium draws the stripes in raster tiles: content it did not draw
# again shows the page's white, as a site's would. A page in one color is drawn as a solid color without tiles.
IDLE_PAGE = """<!doctype html><meta charset="utf-8"><title>Idle NUMBER</title>
<style>html,body{margin:0;height:100%;background:#fff;color:#fff;font:32px -apple-system,system-ui}
main{height:100%;background:repeating-linear-gradient(45deg,rgb(32,96,192) 0 24px,rgb(44,112,212) 24px 48px)}</style>
<main><h1 style="margin:0;padding:24px">Idle page NUMBER</h1></main>"""

# Video a site shows before it is posted, as X does when an MP4 is attached, and streams, as X and YouTube do with
# Media Source Extensions: what the page says it can play, whether each of /media's files plays from a blob address, as
# an attached file does, and whether the fragmented MP4 plays through a MediaSource. VP9 and AV1 recordings the page
# makes itself show that playback works without H.264 and AAC, and VP9 through a MediaSource too.
# window.qa.media.done is set once every answer is in.
MEDIA = """<!doctype html><meta charset="utf-8"><title>Media</title><h1>Media</h1>
<script>
window.qa = {media: {}};
const types = {
  h264: 'video/mp4; codecs="avc1.42E01E"', h264High: 'video/mp4; codecs="avc1.640028"',
  aac: 'audio/mp4; codecs="mp4a.40.2"', h264Aac: 'video/mp4; codecs="avc1.42E01E, mp4a.40.2"',
  vp9: 'video/webm; codecs="vp9"', av1: 'video/webm; codecs="av01.0.05M.08"', av1Mp4: 'video/mp4; codecs="av01.0.05M.08"',
  mp3: 'audio/mpeg'
};
// A muted video element, which may start without a click (an audio element may not), playing a blob or a MediaSource.
function play(source) {
  const element = document.createElement('video');
  element.muted = true;
  element.src = URL.createObjectURL(source);
  document.body.append(element);
  return new Promise(resolve => {
    const done = result => {
      clearTimeout(timer);
      resolve(Object.assign(result, {width: element.videoWidth || 0, height: element.videoHeight || 0,
                                     readyState: element.readyState, audioBytes: element.webkitAudioDecodedByteCount,
                                     videoBytes: element.webkitVideoDecodedByteCount}));
    };
    const timer = setTimeout(() => done({ok: false, error: 'no progress in 8 s'}), 8000);
    element.addEventListener('error', () => done({ok: false, error: element.error ? element.error.code + ' ' + element.error.message : 'error'}));
    element.addEventListener('timeupdate', () => { if (element.currentTime > 0.2) done({ok: true}); });
    element.play().catch(error => done({ok: false, error: String(error)}));
  });
}
// The whole file appended to one SourceBuffer of `type`, then the stream ended, as a site's player does in pieces.
async function playThroughSource(data, type) {
  if (!MediaSource.isTypeSupported(type)) return {ok: false, error: 'MediaSource.isTypeSupported false'};
  const source = new MediaSource();
  const result = play(source);
  await new Promise(resolve => source.addEventListener('sourceopen', resolve, {once: true}));
  const buffer = source.addSourceBuffer(type);
  await new Promise((resolve, reject) => {
    buffer.addEventListener('updateend', resolve, {once: true});
    buffer.addEventListener('error', () => reject(new Error('the SourceBuffer did not take the file')), {once: true});
    buffer.appendBuffer(data);
  });
  source.endOfStream();
  return result;
}
// 1.2 s of a canvas recorded with the first of `mimeTypes` MediaRecorder takes.
async function record(mimeTypes) {
  const mimeType = mimeTypes.find(type => MediaRecorder.isTypeSupported(type));
  if (!mimeType) throw new Error('MediaRecorder takes none of ' + mimeTypes.join(', '));
  const canvas = Object.assign(document.createElement('canvas'), {width: 160, height: 90});
  const context = canvas.getContext('2d');
  let frame = 0;
  const paint = setInterval(() => { context.fillStyle = 'hsl(' + (frame++ * 12) + ' 70% 50%)'; context.fillRect(0, 0, 160, 90); }, 33);
  const recorder = new MediaRecorder(canvas.captureStream(30), {mimeType});
  const chunks = [];
  recorder.ondataavailable = event => chunks.push(event.data);
  const stopped = new Promise(resolve => recorder.onstop = resolve);
  recorder.start();
  await new Promise(resolve => setTimeout(resolve, 1200));
  recorder.stop();
  await stopped;
  clearInterval(paint);
  return new Blob(chunks, {type: 'video/webm'});
}
(async () => {
  const media = window.qa.media;
  const probe = document.createElement('video');
  media.canPlayType = Object.fromEntries(Object.entries(types).map(([name, type]) => [name, probe.canPlayType(type)]));
  media.mediaSource = Object.fromEntries(Object.entries(types).map(([name, type]) => [name, MediaSource.isTypeSupported(type)]));
  media.videoDecoder = (await VideoDecoder.isConfigSupported({codec: 'avc1.42E01E'}).catch(() => ({}))).supported === true;
  media.audioDecoder = (await AudioDecoder.isConfigSupported({codec: 'mp4a.40.2', sampleRate: 44100, numberOfChannels: 1})
    .catch(() => ({}))).supported === true;
  media.play = {};
  const attempt = async (name, run) => {
    try { media.play[name] = await run(); } catch (error) { media.play[name] = {ok: false, error: String(error)}; }
  };
  const file = async name => (await fetch('/media/' + name)).blob();
  for (const name of ['h264-aac.mp4', 'h264.mp4', 'aac.m4a']) {
    await attempt(name, async () => play(await file(name)));
  }
  let vp9 = null;
  await attempt('vp9.webm', async () => play(vp9 = await record(['video/webm; codecs=vp9'])));
  await attempt('av1.webm', async () => play(await record(['video/webm; codecs=av01', 'video/webm; codecs=av1'])));
  // media-fixtures.swift writes H.264 High level 1.3 (avc1.64000d).
  await attempt('h264-aac-fragmented.mp4 through a MediaSource', async () =>
    playThroughSource(await (await file('h264-aac-fragmented.mp4')).arrayBuffer(), 'video/mp4; codecs="avc1.64000d, mp4a.40.2"'));
  await attempt('vp9.webm through a MediaSource', async () => playThroughSource(await vp9.arrayBuffer(), types.vp9));
  media.done = true;
})();
</script>"""

ICONS = {'/icon-blue.png': icon_png((37, 99, 235)), '/icon-green.png': icon_png((22, 163, 74))}


class Handler(BaseHTTPRequestHandler):
    timeout = 30

    def do_GET(self):
        with (args.output_dir / 'requests.jsonl').open('a') as log:
            log.write(json.dumps({'path': self.path, 'ua': self.headers.get('User-Agent')}) + '\n')
        global landed
        if self.path.startswith('/vault/landed'):
            landed += 1
        if self.path == '/qa/landed':
            return self.send(str(landed).encode(), {'Content-Type': 'text/plain', 'Cache-Control': 'no-store'})
        if self.path == '/favicon.ico':
            self.send_response(204)
            self.end_headers()
            return
        headers = {'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store'}
        if self.path.startswith('/cacheable/'):
            return self.send(secrets.token_bytes(2 << 20), {'Content-Type': 'application/octet-stream',
                                                            'Cache-Control': 'public, max-age=86400'})
        if self.path.startswith('/cookie-check/'):
            return self.cookie_check()
        if self.path.startswith('/follow/'):
            return self.follow()
        if self.path.startswith('/shapes/'):
            return self.shapes()
        if self.path.startswith('/slow-redirect'):
            time.sleep(1.5)
            self.send_response(302)
            self.send_header('Location', '/second')
            self.send_header('Content-Length', '0')
            self.end_headers()
            return
        if self.path.startswith('/no-content'):
            self.send_response(204)
            self.end_headers()
            return
        if self.path.startswith('/slow'):
            query = self.path.partition('?')[2]
            milliseconds = int(dict(part.partition('=')[::2] for part in query.split('&') if part).get('ms', '1500'))
            time.sleep(milliseconds / 1000)
            payload = SLOW.encode()
        elif self.path.startswith('/busy'):
            payload = BUSY.encode()
        elif self.path.startswith('/isolation'):
            payload = ISOLATION.encode()
        elif self.path.startswith('/vault/login'):
            payload = VAULT_LOGIN.encode()
        elif self.path.startswith('/vault/frame-signin'):
            payload = VAULT_FRAME_SIGNIN.encode()
        elif self.path.startswith('/vault/frame'):
            payload = VAULT_FRAME.encode()
        elif self.path.startswith('/vault/get'):
            payload = VAULT_GET.encode()
        elif self.path.startswith('/vault/elsewhere'):
            payload = VAULT_ELSEWHERE.encode()
        elif self.path.startswith('/vault/landed'):
            payload = VAULT_LANDED.encode()
        elif self.path.startswith('/vault/react'):
            payload = VAULT_REACT.encode()
        elif self.path.startswith('/vault/otp/agent-setup'):
            payload = VAULT_OTP_AGENT_SETUP.encode()
        elif self.path.startswith('/vault/otp/setup'):
            payload = VAULT_OTP_SETUP.encode()
        elif self.path.startswith('/vault/otp/export'):
            payload = VAULT_OTP_EXPORT.encode()
        elif self.path.startswith('/vault/otp/dialog'):
            payload = VAULT_OTP_DIALOG.encode()
        elif self.path.startswith('/vault/otp/decoys'):
            payload = VAULT_OTP_DECOYS.encode()
        elif self.path.startswith('/vault/otp/cases'):
            payload = VAULT_OTP_CASES.encode()
        elif self.path.startswith('/vault/otp'):
            payload = VAULT_OTP.encode()
        elif self.path.startswith('/vault/reveal'):
            payload = VAULT_REVEAL.encode()
        elif self.path.startswith('/vault/step'):
            payload = VAULT_STEP.encode()
        elif self.path.startswith('/vault/signup'):
            payload = VAULT_SIGNUP.encode()
        elif self.path.startswith('/vault/change-dialog'):
            payload = VAULT_CHANGE_DIALOG.encode()
        elif self.path.startswith('/vault/change'):
            payload = VAULT_CHANGE.encode()
        elif self.path.startswith('/vault/recover'):
            payload = VAULT_RECOVER.encode()
        elif self.path.startswith('/vault/reset-dialog'):
            payload = VAULT_RESET_DIALOG.encode()
        elif self.path.startswith('/vault/first'):
            payload = VAULT_FIRST.encode()
        elif self.path.startswith('/vault/second'):
            payload = VAULT_SECOND.encode()
        elif self.path.startswith('/vault/iam'):
            payload = VAULT_IAM.encode()
        elif self.path.startswith('/vault/org'):
            payload = VAULT_ORG.encode()
        elif self.path.startswith('/vault/plain-change'):
            payload = VAULT_PLAIN_CHANGE.encode()
        elif self.path.startswith('/vault/address'):
            payload = VAULT_ADDRESS.encode()
        elif self.path.startswith('/vault/card'):
            payload = VAULT_CARD.encode()
        elif self.path.startswith('/vault/webauthn'):
            payload = VAULT_WEBAUTHN.encode()
        elif self.path.startswith('/passkey'):
            payload = PASSKEY.encode()
        elif self.path.startswith('/compat/frame'):
            payload = COMPAT_FRAME.encode()
        elif self.path.startswith('/compat/echo'):
            payload = (self.headers.get('Cookie') or '').encode()
            headers = {'Content-Type': 'text/plain', 'Cache-Control': 'no-store'}
        elif self.path.startswith('/compat/doc.pdf'):
            payload = PDF
            headers = {'Content-Type': 'application/pdf'}
        elif self.path.startswith('/compat'):
            payload = (COMPAT.replace('TLS_ORIGIN', 'https://127.0.0.1:%d' % tls_port)
                       .replace('FRAME_ORIGIN', 'http://localhost:%d' % server.server_port)).encode()
        elif self.path.startswith('/basic-auth'):
            expected = 'Basic ' + base64.b64encode(b'qa:secret').decode()
            if self.headers.get('Authorization') == expected:
                payload = AUTHORIZED.encode()
            else:
                payload = UNAUTHORIZED.encode()
                self.send_response(401)
                self.send_header('WWW-Authenticate', 'Basic realm="Yardlet QA"')
                for name, value in headers.items():
                    self.send_header(name, value)
                self.send_header('Content-Length', str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)
                return
        elif self.path.startswith('/login-frame'):
            query = dict(part.partition('=')[::2] for part in self.path.partition('?')[2].split('&') if part)
            payload = LOGIN_FRAME.replace('SRC', html.escape(unquote(query.get('src', '')))).encode()
        elif self.path.startswith('/login'):
            query = dict(part.partition('=')[::2] for part in self.path.partition('?')[2].split('&') if part)
            field = query.get('autofocus')
            payload = (LOGIN.replace('<input id="%s"' % field, '<input id="%s" autofocus' % field) if field else LOGIN).encode()
        elif self.path.startswith('/spa'):
            payload = SPA.encode()
        elif self.path in ICONS:
            payload = ICONS[self.path]
            headers = {'Content-Type': 'image/png'}
        elif self.path.startswith('/download'):
            query = dict(part.partition('=')[::2] for part in self.path.partition('?')[2].split('&') if part)
            name = ''.join(c for c in unquote(query.get('name', 'qa-download.txt')) if c.isalnum() or c in '.-_')
            payload = b'Yardlet browser QA download\n'
            headers = {'Content-Type': 'text/plain', 'Content-Disposition': 'attachment; filename="%s"' % name}
        elif self.path.startswith('/second'):
            payload = SECOND.encode()
        elif self.path.startswith('/everyday'):
            payload = EVERYDAY.encode()
        elif self.path.startswith('/animation'):
            payload = ANIMATION.encode()
        elif self.path.startswith('/a11y'):
            payload = ACCESSIBILITY.encode()
        elif self.path.startswith('/large'):
            payload = large_page().encode()
        elif self.path.startswith('/remote-perf'):
            payload = remote_perf_page().encode()
        elif self.path.startswith('/remote-frames'):
            payload = REMOTE_FRAMES.encode()
        elif self.path.startswith('/remote-copy-next'):
            payload = REMOTE_COPY_NEXT.encode()
        elif self.path.startswith('/remote-copy'):
            payload = REMOTE_COPY.encode()
        elif self.path.startswith('/tall'):
            payload = TALL.encode()
        elif self.path.startswith('/viewport'):
            payload = VIEWPORT.encode()
        elif self.path.startswith('/responsive'):
            payload = RESPONSIVE.encode()
        elif self.path.startswith('/navigate/stuck-unload'):
            payload = sites(STUCK_UNLOAD).encode()
        elif self.path.startswith('/navigate/stuck-frame'):
            payload = STUCK_FRAME.encode()
        elif self.path.startswith('/frames/inner'):
            payload = FRAMES_INNER.encode()
        elif self.path.startswith('/frames/cross'):
            payload = sites(FRAMES_CROSS).encode()
        elif self.path.startswith('/frames/nested'):
            payload = FRAMES_NESTED.encode()
        elif self.path.startswith('/frames'):
            payload = sites(FRAMES).encode()
        elif self.path.startswith('/select-test/frame'):
            payload = SELECT_FRAME.encode()
        elif self.path.startswith('/select-test'):
            host = self.headers.get('Host', '').split(':')[0].strip().lower()
            other_host = '127.0.0.1' if host == 'localhost' else 'localhost'
            other = 'http://%s:%d' % (other_host, self.server.server_port)
            payload = (SELECT_TEST + '\n<h2>Cross-origin iframe</h2>\n'
                       '<iframe id="select-iframe" src="' + other + '/select-test/frame" '
                       'style="width:320px;height:120px;border:1px solid #999"></iframe>\n'
                       '<p id="iframe-result">iframe: none</p>\n'
                       '<script>window.addEventListener("message",e=>{if(e.data&&e.data.selectFrame)'
                       'document.getElementById("iframe-result").textContent="iframe: "+e.data.selectFrame});</script>').encode()
        elif self.path.startswith('/handoff'):
            payload = PERSON_CHECK.encode()
        elif self.path.startswith('/pick'):
            payload = PICK.encode()
        elif self.path.startswith('/popups/frame'):
            payload = sites(POPUPS_FRAME).encode()
        elif self.path.startswith('/popups/reply'):
            payload = sites(POPUPS_REPLY).encode()
        elif self.path.startswith('/popups'):
            payload = sites(POPUPS).encode()
        elif self.path.startswith('/checkout/frame'):
            payload = sites(CHECKOUT_FRAME).encode()
        elif self.path.startswith('/checkout/redirect'):
            payload = sites(CHECKOUT_REDIRECT).encode()
        elif self.path.startswith('/checkout/popup'):
            payload = sites(CHECKOUT_POPUP).encode()
        elif self.path.startswith('/checkout/address'):
            payload = CHECKOUT_ADDRESS.encode()
        elif self.path.startswith('/checkout/wallet'):
            payload = CHECKOUT_WALLET.encode()
        elif self.path.startswith('/checkout'):
            payload = CHECKOUT.encode()
        elif self.path.startswith('/acs/popup'):
            payload = sites(ISSUER_POPUP).encode()
        elif self.path.startswith('/media/'):
            name = Path(unquote(self.path.partition('?')[0])).name
            payload = (args.output_dir / 'media' / name).read_bytes()
            headers = {'Content-Type': 'audio/mp4' if name.endswith('.m4a') else 'video/mp4'}
        elif self.path.startswith('/media'):
            payload = MEDIA.encode()
        elif self.path.startswith('/saver/frame'):
            payload = SAVER_FRAME.encode()
        elif self.path.startswith('/saver/page'):
            query = dict(part.partition('=')[::2] for part in self.path.partition('?')[2].split('&') if part)
            payload = sites(SAVER_PAGE).replace('NUMBER', html.escape(query.get('n', '0'))).encode()
        elif self.path.startswith('/saver/media'):
            payload = SAVER_MEDIA.encode()
        elif self.path.startswith('/saver/form'):
            payload = SAVER_FORM.encode()
        elif self.path.startswith('/saver/csp'):
            payload = SAVER_CSP.encode()
            headers = dict(headers, **{'Content-Security-Policy': "default-src 'none'; script-src 'none'"})
        elif self.path.startswith('/saver/next'):
            payload = SAVER_NEXT.encode()
        elif self.path.startswith('/idle'):
            query = dict(part.partition('=')[::2] for part in self.path.partition('?')[2].split('&') if part)
            payload = IDLE_PAGE.replace('NUMBER', html.escape(query.get('n', '0'))).encode()
        else:
            payload = PAGE.encode()
        self.send(payload, headers)

    def do_POST(self):
        """The checkout's form posts: the card form, and the issuer's and merchant's 3-D Secure pages. The
        log names the fields only."""
        length = int(self.headers.get('Content-Length') or 0)
        fields = {name: values[0] for name, values in parse_qs(self.rfile.read(length).decode()).items()}
        with (args.output_dir / 'requests.jsonl').open('a') as log:
            log.write(json.dumps({'path': self.path, 'method': 'POST', 'fields': sorted(fields)}) + '\n')
        global landed
        if self.path.startswith('/vault/landed'):
            landed += 1
        if self.path.startswith('/follow/accounts'):
            sent = dict(part.strip().partition('=')[::2] for part in (self.headers.get('Cookie') or '').split(';'))
            accounts = [name for name in sent.get('qa_accounts', '').split('.') if name]
            user = ''.join(c for c in fields.get('user', '') if c.isalnum())
            if user and user not in accounts:
                accounts.append(user)
            session = secrets.token_hex(8)
            cookie = '%s=%s; Path=/; HttpOnly; SameSite=Lax; Max-Age=3600'
            return self.redirect('/follow/accounts', [cookie % ('qa_accounts', '.'.join(accounts))]
                                 + [cookie % ('qa_s%02d' % index, session) for index in range(1, FOLLOW_SESSION_COOKIES + 1)]
                                 + ['qa_seen=%s; Path=/; SameSite=Lax; Max-Age=3600' % session])
        if self.path.startswith('/shapes/'):
            return self.shapes()
        if self.path.startswith('/checkout/done'):
            payload = PAID
        elif self.path.startswith('/checkout/shipped'):
            payload = PAID.replace('Paid', 'Shipped')
        elif self.path.startswith('/acs/method'):
            payload = auto_post(sites('MERCHANT/checkout/method-done'), {'threeDSMethodData': 'qa'})
        elif self.path.startswith('/checkout/method-done'):
            payload = "<!doctype html><script>parent.postMessage({step: 'method'}, '*')</script>"
        elif self.path.startswith('/acs/challenge'):
            payload = ISSUER_CHALLENGE.replace('RETURN', html.escape(fields.get('return', '')))
        elif self.path.startswith('/acs/verify'):
            payload = auto_post(fields.get('return', ''), {'cres': 'authenticated'})
        elif self.path.startswith('/checkout/complete'):
            payload = "<!doctype html><script>parent.postMessage({step: 'challenge', result: '%s'}, '*')</script>" % (
                html.escape(fields.get('cres', '')))
        elif self.path.startswith('/vault/landed'):
            payload = VAULT_LANDED
        elif self.path.startswith('/checkout/return'):
            payload = '<!doctype html><meta charset="utf-8"><title>Checkout returned</title><h1>%s</h1>' % (
                html.escape(fields.get('cres', '')))
        else:
            self.send_response(404)
            self.send_header('Content-Length', '0')
            self.end_headers()
            return
        self.send(payload.encode(), {'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store'})

    def follow(self):
        """Several accounts in one sign-in (FOLLOW_ACCOUNTS above)."""
        route = self.path.partition('?')[0]
        if route == '/follow/accounts':
            return self.send(FOLLOW_ACCOUNTS.encode(), {'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store'})
        self.send_response(404)
        self.send_header('Content-Length', '0')
        self.end_headers()

    def shapes(self):
        """The sign-in whose cookies the site sets and deletes host-only (SHAPES_LOGIN above)."""
        route, _, query = self.path.partition('?')
        received = {}
        for part in (self.headers.get('Cookie') or '').split(';'):
            name, _, value = part.strip().partition('=')
            if name.startswith('qa_'):
                received.setdefault(name, []).append(value)
        page = {'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store'}
        if route == '/shapes/login':
            shapes_prb['last'] = str(time.time_ns())
            state = {'passwordless': 'qa_npw' in received, 'weird': 'weird' in query, 'received': received}
            payload = (SHAPES_LOGIN.replace('FIELD', SHAPES_PASSWORDLESS if state['passwordless'] else SHAPES_PASSWORD)
                       .replace('WEIRD', 'Your credentials look weird.' if state['weird'] else '')
                       .replace('STATE', json.dumps(state)))
            return self.send(payload.encode(), dict(page, **{
                'Set-Cookie': 'qa_prb=%s; Path=/; HttpOnly; SameSite=Lax' % shapes_prb['last']}))
        if route == '/shapes/show':
            return self.send(b'{"error":"0"}', {'Content-Type': 'application/json', 'Cache-Control': 'no-store',
                                                'Set-Cookie': 'qa_npw=0; Max-Age=0; Path=/; HttpOnly'})
        if route == '/shapes/verify':
            first = received.get('qa_prb', [None])[0]
            return self.redirect('/shapes/account' if first == shapes_prb['last'] else '/shapes/login?weird', [])
        if route == '/shapes/account':
            return self.send(SHAPES_ACCOUNT.encode(), page)
        self.send_response(404)
        self.send_header('Content-Length', '0')
        self.end_headers()

    def cookie_check(self):
        """The sign-in's cookie check across two sites (COOKIE_SIGN_IN above)."""
        route = self.path.partition('?')[0]
        stamp = time.time_ns()
        page = {'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store'}
        if route == '/cookie-check/start':
            return self.redirect(ORIGINS['ISSUER'] + '/cookie-check/set', [])
        if route == '/cookie-check/set':
            return self.redirect('/cookie-check/verify', [
                '%s=%d; Path=/; Secure; HttpOnly; SameSite=None' % (name, stamp) for name in COOKIE_SIGN_IN])
        if route == '/cookie-check/console':
            return self.send(sites(COOKIE_CONSOLE).encode(), page)
        if route == '/cookie-check/frame':
            return self.send(COOKIE_FRAME.encode(), dict(page, **{'Set-Cookie': [
                'qa_partitioned=%d; Path=/; Secure; SameSite=None; Partitioned' % stamp,
                'qa_thirdparty=%d; Path=/; Secure; SameSite=None' % stamp]}))
        if route == '/cookie-check/verify':
            counts = {}
            for part in (self.headers.get('Cookie') or '').split(';'):
                name = part.strip().partition('=')[0]
                if name:
                    counts[name] = counts.get(name, 0) + 1
            missing = [name for name in COOKIE_SIGN_IN if name not in counts]
            twice = sorted(name for name, count in counts.items() if count > 1)
            leaked = [name for name in ['qa_partitioned'] if name in counts]
            check = {'status': 'CookieMismatch' if missing or twice or leaked else 'ok', 'missing': missing,
                     'twice': twice, 'leaked': leaked, 'names': sorted(counts),
                     'userAgent': self.headers.get('User-Agent'), 'secChUa': self.headers.get('Sec-CH-UA'),
                     'secChUaPlatform': self.headers.get('Sec-CH-UA-Platform')}
            payload = ('<!doctype html><meta charset="utf-8"><title>%s</title><h1>%s</h1><script>window.qa = '
                       '{cookieCheck: %s}</script>' % (check['status'], check['status'], json.dumps(check)))
            return self.send(payload.encode(), page)
        self.send_response(404)
        self.send_header('Content-Length', '0')
        self.end_headers()

    def redirect(self, location, cookies):
        self.send_response(302)
        self.send_header('Location', location)
        for cookie in cookies:
            self.send_header('Set-Cookie', cookie)
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', '0')
        self.end_headers()

    def send(self, payload, headers):
        self.send_response(200)
        for name, value in headers.items():
            for one in value if isinstance(value, list) else [value]:
                self.send_header(name, one)
        self.send_header('Content-Length', str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def log_message(self, *args):
        pass


server = ThreadingHTTPServer(('127.0.0.1', args.port), Handler)
# The card issuer's site for the checkout pages: the same pages on another port, reached as localhost.
issuer = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
threading.Thread(target=issuer.serve_forever, daemon=True).start()
ORIGINS = {'MERCHANT': f'http://127.0.0.1:{server.server_port}', 'ISSUER': f'http://localhost:{issuer.server_port}'}


def sites(text):
    """`text` with the checkout's merchant and issuer origins in place of MERCHANT and ISSUER."""
    for name, origin in ORIGINS.items():
        text = text.replace(name, origin)
    return text


(args.output_dir / 'port').write_text(str(server.server_port))
# The same pages over HTTPS with a self-signed certificate, for the certificate error a browser shows.
tls_port = 0
try:
    certificate, key = args.output_dir / 'tls-cert.pem', args.output_dir / 'tls-key.pem'
    subprocess.run(['/usr/bin/openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
                    '-subj', '/CN=127.0.0.1', '-keyout', str(key), '-out', str(certificate)],
                   check=True, capture_output=True)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(certificate, key)

    class TLSServer(ThreadingHTTPServer):
        # The handshake runs in the request's own thread, so a connection that never finishes it (a
        # speculative one) cannot hold up the next.
        def get_request(self):
            connection, address = self.socket.accept()
            return context.wrap_socket(connection, server_side=True, do_handshake_on_connect=False), address

    tls_server = TLSServer(('127.0.0.1', 0), Handler)
    tls_port = tls_server.server_port
    threading.Thread(target=tls_server.serve_forever, daemon=True).start()
except (OSError, subprocess.CalledProcessError) as error:
    print(f'no HTTPS server: {error}', flush=True)
(args.output_dir / 'tls-port').write_text(str(tls_port))
print(f'http://127.0.0.1:{server.server_port}/', flush=True)
server.serve_forever()
