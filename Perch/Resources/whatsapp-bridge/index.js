// Perch WhatsApp bridge — a Node sidecar spawned and supervised by the macOS
// app. It links to WhatsApp via Baileys (an unofficial WhatsApp-Web client),
// keeps a small event-sourced store of chats and recent messages, and speaks
// newline-delimited JSON with Perch over stdio.
//
// Protocol (one JSON object per line):
//   Perch → us   (stdin) : {"id":<n>,"method":"<name>","params":{...}}
//   us → Perch   (stdout): {"id":<n>,"result":<value>}  |  {"id":<n>,"error":"..."}
//   us → Perch   (stdout): {"event":"<name>","data":<value>}   (unsolicited)
//
// Methods: status, listChats, getMessages{jid,limit}, sendMessage{jid,text}, logout
// Events : qr(string) · connection(connecting|open|close) · ready · store-updated
//
// Auth and the chat cache live in a directory passed as argv[2], under Perch's
// Application Support — nothing WhatsApp-related is written anywhere else.

import makeWASocket, {
  useMultiFileAuthState,
  DisconnectReason,
  fetchLatestBaileysVersion,
} from '@whiskeysockets/baileys'
import { Boom } from '@hapi/boom'
import pino from 'pino'
import fs from 'fs'
import path from 'path'

// Baileys logs verbosely to stdout by default, which would corrupt our
// JSON-lines protocol. Silence it; Perch surfaces state via our own events.
const logger = pino({ level: 'silent' })

const DATA_DIR = process.argv[2] || path.join(process.cwd(), 'perch-wa-data')
const AUTH_DIR = path.join(DATA_DIR, 'auth')
const CACHE_FILE = path.join(DATA_DIR, 'chats.json')
const MAX_MESSAGES_PER_CHAT = 40
const MAX_CHATS = 5000 // hold a full account's chat list without evicting

fs.mkdirSync(AUTH_DIR, { recursive: true })

// Lightweight diagnostics: append history-sync milestones to a file so a link
// problem can be measured after the fact. Bounded — capped at ~200 KB.
const DEBUG_LOG = path.join(DATA_DIR, 'debug.log')
function debugLog(message) {
  try {
    fs.appendFileSync(DEBUG_LOG, new Date().toISOString() + ' ' + message + '\n')
    if (fs.statSync(DEBUG_LOG).size > 200_000) {
      fs.writeFileSync(DEBUG_LOG, fs.readFileSync(DEBUG_LOG).slice(-100_000))
    }
  } catch { /* diagnostics only */ }
}

// ---- output helpers ---------------------------------------------------------

function send(obj) {
  process.stdout.write(JSON.stringify(obj) + '\n')
}
function emit(event, data) {
  send({ event, data })
}

// ---- event-sourced store ----------------------------------------------------
// Baileys no longer ships an in-memory store, so we assemble one from events:
// chats:   jid -> { jid, name, unreadCount, lastTs, lastText, isGroup }
// messages:jid -> [ { text, fromMe, ts, senderName } ]  (newest last, capped)

let chats = new Map()
let messages = new Map()

function loadCache() {
  try {
    const raw = JSON.parse(fs.readFileSync(CACHE_FILE, 'utf8'))
    chats = new Map(raw.chats || [])
    messages = new Map(raw.messages || [])
  } catch {
    /* first run, or cache cleared — start empty */
  }
}

let saveTimer = null
function saveCacheSoon() {
  if (saveTimer) return
  saveTimer = setTimeout(() => {
    saveTimer = null
    try {
      fs.writeFileSync(
        CACHE_FILE,
        JSON.stringify({ chats: [...chats], messages: [...messages] })
      )
    } catch (e) {
      emit('log', 'cache write failed: ' + e.message)
    }
  }, 1500)
}

function jidIsGroup(jid) {
  return typeof jid === 'string' && jid.endsWith('@g.us')
}

function textOf(message) {
  const m = message.message
  if (!m) return null
  return (
    m.conversation ||
    m.extendedTextMessage?.text ||
    m.imageMessage?.caption ||
    m.videoMessage?.caption ||
    m.documentMessage?.caption ||
    null
  )
}

function upsertChatMeta(jid, patch) {
  if (!jid || jid === 'status@broadcast') return
  const existing = chats.get(jid) || {
    jid,
    name: jidIsGroup(jid) ? jid.split('@')[0] : jid.split('@')[0],
    unreadCount: 0,
    lastTs: 0,
    lastText: '',
    isGroup: jidIsGroup(jid),
  }
  chats.set(jid, { ...existing, ...patch })
  if (chats.size > MAX_CHATS) {
    // Drop the oldest by lastTs.
    const oldest = [...chats.values()].sort((a, b) => a.lastTs - b.lastTs)[0]
    if (oldest) {
      chats.delete(oldest.jid)
      messages.delete(oldest.jid)
    }
  }
}

function recordMessage(msg, { markUnread }) {
  const jid = msg.key?.remoteJid
  if (!jid || jid === 'status@broadcast') return
  const text = textOf(msg)
  if (!text) return
  const ts = Number(msg.messageTimestamp) || Math.floor(Date.now() / 1000)
  const fromMe = !!msg.key.fromMe

  const list = messages.get(jid) || []
  list.push({
    text,
    fromMe,
    ts,
    senderName: msg.pushName || null,
  })
  while (list.length > MAX_MESSAGES_PER_CHAT) list.shift()
  messages.set(jid, list)

  const chat = chats.get(jid)
  const unread =
    markUnread && !fromMe ? (chat?.unreadCount || 0) + 1 : chat?.unreadCount || 0
  upsertChatMeta(jid, {
    lastTs: Math.max(ts, chat?.lastTs || 0),
    lastText: text,
    unreadCount: unread,
    name: chat?.name && chat.name !== jid.split('@')[0] ? chat.name : msg.pushName || chat?.name,
  })
  saveCacheSoon()
}

// ---- connection -------------------------------------------------------------

let sock = null
let connectionState = 'connecting'

async function connect() {
  const { state, saveCreds } = await useMultiFileAuthState(AUTH_DIR)
  const { version } = await fetchLatestBaileysVersion()

  sock = makeWASocket({
    version,
    auth: state,
    logger,
    // We render the QR ourselves inside Perch, not in a terminal.
    printQRInTerminal: false,
    markOnlineOnConnect: false, // don't steal notifications from the phone
    syncFullHistory: true, // pull the recent history of every chat on link,
                           // not just a handful — WhatsApp still caps how far
                           // back a linked device may see, but this is the
                           // difference between a few chats and all active ones
  })

  sock.ev.on('creds.update', saveCreds)

  sock.ev.on('connection.update', (update) => {
    const { connection, lastDisconnect, qr } = update
    if (qr) { emit('qr', qr); debugLog('QR shown (awaiting scan)') }
    if (connection) {
      connectionState = connection
      emit('connection', connection)
      debugLog('connection: ' + connection)
    }
    if (connection === 'open') emit('ready', true)
    if (connection === 'close') {
      const code = new Boom(lastDisconnect?.error)?.output?.statusCode
      if (code === DisconnectReason.loggedOut) {
        // Phone unlinked us (or a ban). Wipe auth so the next start re-pairs.
        try { fs.rmSync(AUTH_DIR, { recursive: true, force: true }) } catch {}
        fs.mkdirSync(AUTH_DIR, { recursive: true })
        emit('connection', 'logged-out')
      } else {
        // Transient — reconnect.
        setTimeout(connect, 2000)
      }
    }
  })

  // Initial history dump after linking.
  sock.ev.on('messaging-history.set', (h) => {
    const histChats = h.chats || []
    const histMsgs = h.messages || []
    for (const c of histChats) {
      upsertChatMeta(c.id, {
        name: c.name || c.id.split('@')[0],
        unreadCount: c.unreadCount || 0,
      })
    }
    for (const m of histMsgs) recordMessage(m, { markUnread: false })
    debugLog(`history.set chats+${histChats.length} msgs+${histMsgs.length} isLatest=${h.isLatest} progress=${h.progress} syncType=${h.syncType} → total chats ${chats.size}`)
    // Let Perch show progress so the user waits instead of relinking (which
    // restarts the sync from zero). progress climbs 0→100; isLatest marks the
    // final chunk.
    emit('history-progress', { progress: h.progress ?? null, isLatest: !!h.isLatest, total: chats.size })
    emit('store-updated', chats.size)
    saveCacheSoon()
  })

  sock.ev.on('chats.upsert', (incoming) => {
    for (const c of incoming) {
      upsertChatMeta(c.id, { name: c.name || undefined, unreadCount: c.unreadCount || 0 })
    }
    debugLog(`chats.upsert +${incoming.length} → total chats ${chats.size}`)
    emit('store-updated', chats.size)
  })

  sock.ev.on('chats.update', (updates) => {
    for (const c of updates) {
      if (!c.id) continue
      const patch = {}
      if (c.name != null) patch.name = c.name
      if (c.unreadCount != null) patch.unreadCount = c.unreadCount
      if (Object.keys(patch).length) upsertChatMeta(c.id, patch)
    }
  })

  sock.ev.on('messages.upsert', ({ messages: incoming, type }) => {
    for (const m of incoming) {
      recordMessage(m, { markUnread: type === 'notify' })
      // A genuinely new inbound message (not history, not our own) — tell
      // Perch so it can notify and re-analyse, the way the Slack watcher does.
      if (type === 'notify' && !m.key?.fromMe && m.key?.remoteJid !== 'status@broadcast') {
        const jid = m.key.remoteJid
        const text = textOf(m)
        if (text) {
          emit('new-message', {
            jid,
            name: chats.get(jid)?.name || m.pushName || jid.split('@')[0],
            text,
            isGroup: jidIsGroup(jid),
          })
        }
      }
    }
    emit('store-updated', chats.size)
  })
}

// ---- request handling -------------------------------------------------------

async function handle(method, params = {}) {
  switch (method) {
    case 'status':
      return { connection: connectionState, chats: chats.size }

    case 'listChats': {
      const limit = params.limit || 100
      return [...chats.values()]
        .sort((a, b) => b.lastTs - a.lastTs)
        .slice(0, limit)
    }

    case 'getMessages': {
      const list = messages.get(params.jid) || []
      const limit = params.limit || 20
      return list.slice(-limit)
    }

    case 'markRead': {
      const chat = chats.get(params.jid)
      if (chat) upsertChatMeta(params.jid, { unreadCount: 0 })
      saveCacheSoon()
      return true
    }

    case 'sendMessage': {
      if (!sock || connectionState !== 'open') throw new Error('not connected')
      const jid = params.jid
      await sock.sendMessage(jid, { text: params.text })
      // Reflect our own send locally so the transcript stays complete.
      recordMessage(
        { key: { remoteJid: jid, fromMe: true }, message: { conversation: params.text }, messageTimestamp: Math.floor(Date.now() / 1000) },
        { markUnread: false }
      )
      return true
    }

    case 'logout': {
      try { await sock?.logout() } catch {}
      try { fs.rmSync(AUTH_DIR, { recursive: true, force: true }) } catch {}
      fs.mkdirSync(AUTH_DIR, { recursive: true })
      return true
    }

    default:
      throw new Error('unknown method: ' + method)
  }
}

// ---- stdin loop -------------------------------------------------------------

let buffer = ''
process.stdin.on('data', async (chunk) => {
  buffer += chunk
  let index
  while ((index = buffer.indexOf('\n')) >= 0) {
    const line = buffer.slice(0, index).trim()
    buffer = buffer.slice(index + 1)
    if (!line) continue
    let request
    try {
      request = JSON.parse(line)
    } catch {
      continue
    }
    try {
      const result = await handle(request.method, request.params)
      send({ id: request.id, result })
    } catch (e) {
      send({ id: request.id, error: e.message })
    }
  }
})

process.stdin.on('end', () => process.exit(0))

loadCache()
connect().catch((e) => {
  emit('connection', 'error')
  emit('log', 'connect failed: ' + e.message)
  process.exit(1)
})
