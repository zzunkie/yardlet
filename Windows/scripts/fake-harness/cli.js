#!/usr/bin/env node
'use strict'
const { spawn } = require('child_process')
const fs = require('fs')
const path = require('path')

const args = process.argv.slice(2)
fs.appendFileSync(path.join(__dirname, 'calls.log'), JSON.stringify(args) + '\n')
if (args[0] === '--version') {
  console.log('kimi 1.0.0 (Yardlet stand-in)')
  process.exit(0)
}
if (args[0] === 'login') {
  console.log('Open https://example.test/device on any device, then paste the code here:')
  let pasted = ''
  const done = () => {
    fs.writeFileSync(path.join(__dirname, 'login.txt'), pasted.split('\n')[0].trim())
    console.log('Signed in.')
    process.exit(0)
  }
  process.stdin.setEncoding('utf8')
  process.stdin.on('data', (chunk) => {
    pasted += chunk
    if (pasted.includes('\n')) done()
  })
  process.stdin.on('end', done)
  return
}
if (args[0] !== 'acp') {
  console.error('unknown command: ' + JSON.stringify(args))
  process.exit(2)
}

const child = spawn(process.execPath, ['-e', 'setTimeout(() => {}, 300000)'],
  { detached: true, stdio: 'ignore', windowsHide: true })
child.unref()
fs.writeFileSync(path.join(__dirname, 'grandchild.pid'), String(child.pid))
fs.writeFileSync(path.join(__dirname, 'cli.pid'), String(process.pid))

let buffer = ''
process.stdin.setEncoding('utf8')
process.stdin.on('data', (chunk) => {
  buffer += chunk
  let newline
  while ((newline = buffer.indexOf('\n')) >= 0) {
    const line = buffer.slice(0, newline).trim()
    buffer = buffer.slice(newline + 1)
    let message
    try { message = JSON.parse(line) } catch { continue }
    handle(message)
  }
})
setInterval(() => {}, 60000)

const send = (message) => process.stdout.write(JSON.stringify({ jsonrpc: '2.0', ...message }) + '\n')
const update = (sessionId, value) => send({ method: 'session/update', params: { sessionId, update: value } })
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))
const waiting = new Map()
let nextRequest = 1
let sessions = 0
let turns = 0
const folders = new Map()
const cancelled = new Set()

const saved = {
  sessionId: 'stand-in-saved-1',
  title: 'Summarize the open issues',
  request: 'Summarize the open issues',
  answer: 'Two issues are open: the importer and the sidebar.'
}

function list(message) {
  const cwd = (message.params && message.params.cwd) || ''
  fs.appendFileSync(path.join(__dirname, 'lists.log'), cwd + '\n')
  const sessions = cwd && path.resolve(cwd) === cwd
    ? [{ sessionId: saved.sessionId, cwd, title: saved.title, updatedAt: new Date(Date.now() - 3600 * 1000).toISOString() }]
    : []
  send({ id: message.id, result: { sessions } })
}

function replaySaved(sessionId) {
  update(sessionId, { sessionUpdate: 'user_message_chunk', content: { type: 'text', text: saved.request } })
  update(sessionId, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: saved.answer } })
}

function ask(method, params) {
  const id = 'stand-in-' + nextRequest++
  send({ id, method, params })
  return new Promise((resolve) => waiting.set(id, resolve))
}

function handle(message) {
  if (message.id !== undefined && message.method === undefined) {
    const resolve = waiting.get(message.id)
    waiting.delete(message.id)
    if (resolve) resolve(message.result)
    return
  }
  switch (message.method) {
    case 'initialize':
      send({ id: message.id, result: { protocolVersion: 1,
        agentCapabilities: { loadSession: true, sessionCapabilities: { list: {} } }, authMethods: [] } })
      break
    case 'session/list':
      list(message)
      break
    case 'session/new':
      sessions += 1
      folders.set('stand-in-session-' + sessions, message.params.cwd)
      send({ id: message.id, result: { sessionId: 'stand-in-session-' + sessions } })
      break
    case 'session/load':
      folders.set(message.params.sessionId, message.params.cwd)
      if (message.params.sessionId === saved.sessionId) replaySaved(saved.sessionId)
      send({ id: message.id, result: null })
      break
    case 'session/prompt':
      prompt(message)
      break
    case 'session/cancel':
      cancelled.add(message.params.sessionId)
      fs.appendFileSync(path.join(__dirname, 'cancels.log'), message.params.sessionId + '\n')
      break
    default:
      if (message.id !== undefined) send({ id: message.id, error: { code: -32601, message: 'not served by the stand-in' } })
  }
}

async function prompt(message) {
  const sessionId = message.params.sessionId
  const text = (message.params.prompt || []).map((part) => part.text || '').join(' ')
  turns += 1
  cancelled.delete(sessionId)
  const stopped = () => {
    if (!cancelled.has(sessionId)) return false
    send({ id: message.id, result: { stopReason: 'cancelled' } })
    return true
  }
  update(sessionId, { sessionUpdate: 'tool_call', toolCallId: 'read-' + turns, title: 'Reading README.md', kind: 'read', status: 'completed' })
  await sleep(300)
  const answer = await ask('session/request_permission', {
    sessionId,
    toolCall: { toolCallId: 'edit-' + turns, title: 'Edit',
      content: [{ type: 'content', content: { type: 'text', text: 'Requesting approval to edit README.md' } }] },
    options: [
      { optionId: 'allow', name: 'Allow', kind: 'allow_once' },
      { optionId: 'reject', name: 'Deny', kind: 'reject_once' }
    ]
  })
  const allowed = answer && answer.outcome && answer.outcome.optionId === 'allow'
  if (stopped()) return
  if (allowed) {
    const file = path.join(folders.get(sessionId) || process.cwd(), 'README.md')
    if (folders.get(sessionId)) {
      fs.writeFileSync(file, '# Project\n\nA project.\n\n## Install\n\n    npm install\n')
      fs.appendFileSync(path.join(__dirname, 'edits.log'), folders.get(sessionId) + '\n')
    }
    update(sessionId, { sessionUpdate: 'tool_call', toolCallId: 'edit-' + turns, title: 'Edit README.md', kind: 'edit',
      status: 'completed', locations: [{ path: file }],
      content: [{ type: 'diff', path: file, oldText: '# Project\n\nA project.\n',
        newText: '# Project\n\nA project.\n\n## Install\n\n    npm install\n' }] })
  }
  const words = allowed
    ? ('Done. I updated **README.md** for “' + text.slice(0, 80) + '”:\n\n- Added the `install` steps.\n- Checked the links.').split(' ')
    : ['Okay,', 'I', 'left', 'README.md', 'as', 'it', 'was.']
  for (let index = 0; index < words.length; index += 1) {
    if (stopped()) return
    update(sessionId, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: (index ? ' ' : '') + words[index] } })
    await sleep(120)
  }
  send({ id: message.id, result: { stopReason: 'end_turn' } })
}
