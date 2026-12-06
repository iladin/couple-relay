/* couple-relay site: hand-lettered headline, self-punching card, relay simulator. */
(() => {
  "use strict";

  const reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  const $ = (sel, root = document) => root.querySelector(sel);
  const $$ = (sel, root = document) => Array.from(root.querySelectorAll(sel));
  const el = (tag, attrs = {}, text) => {
    const n = document.createElement(tag);
    for (const [k, v] of Object.entries(attrs)) n.setAttribute(k, v);
    if (text !== undefined) n.textContent = text;
    return n;
  };
  const SVG = "http://www.w3.org/2000/svg";
  const svg = (tag, attrs = {}, text) => {
    const n = document.createElementNS(SVG, tag);
    for (const [k, v] of Object.entries(attrs)) n.setAttribute(k, v);
    if (text !== undefined) n.textContent = text;
    return n;
  };
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));

  /* ---------------------------------------------------------------- ruler */
  const ruler = $(".ruler");
  for (let i = 1; i <= 80; i++) {
    const s = el("span", i % 10 === 0 ? { class: "ten" } : {}, i % 10 === 0 ? String((i / 10) % 10) : String(i % 10));
    ruler.append(s);
  }

  /* ---------------------------------------------------------------- headline */
  const h1 = $(".handset");
  const cells = [];
  {
    const lines = h1.dataset.lines.split("|");
    h1.setAttribute("aria-label", h1.textContent.trim());
    h1.textContent = "";
    h1.classList.add("ready");
    let n = 0;
    for (const line of lines) {
      const row = el("span", { class: "hs-line", "aria-hidden": "true" });
      // words stay whole; narrow screens wrap between them
      line.split(" ").forEach((word, wi, words) => {
        const w = el("span", { class: "hs-word" });
        for (const ch of wi < words.length - 1 ? word + " " : word) {
          const cell = el("span", { class: "hs-cell" });
          const glyph = el("span", {}, ch === " " ? "\u00a0" : ch);
          // a human hand: tiny, deterministic wobble
          cell.style.setProperty("--tilt", (Math.sin(n * 2.7) * 3.2).toFixed(2) + "deg");
          cell.style.setProperty("--lift", (Math.cos(n * 1.9) * 1.6).toFixed(2) + "px");
          cell.append(glyph);
          w.append(cell);
          if (ch !== " ") cells.push(cell);
          n++;
        }
        row.append(w);
      });
      h1.append(row);
    }
    if (!reduceMotion) cells.forEach((c) => c.classList.add("pending"));
  }

  /* ---------------------------------------------------------------- punch card */
  // IBM 029 keypunch (Hollerith) codes. Rows: 12, 11, 0, 1..9
  const ROWS = ["12", "11", "0", "1", "2", "3", "4", "5", "6", "7", "8", "9"];
  const SPECIAL = {
    "&": ["12"], "-": ["11"], "/": ["0", "1"],
    ".": ["12", "3", "8"], "<": ["12", "4", "8"], "(": ["12", "5", "8"], "+": ["12", "6", "8"], "|": ["12", "7", "8"],
    "!": ["11", "2", "8"], "$": ["11", "3", "8"], "*": ["11", "4", "8"], ")": ["11", "5", "8"], ";": ["11", "6", "8"],
    ",": ["0", "3", "8"], "%": ["0", "4", "8"], "_": ["0", "5", "8"], ">": ["0", "6", "8"], "?": ["0", "7", "8"],
    ":": ["2", "8"], "#": ["3", "8"], "@": ["4", "8"], "'": ["5", "8"], "=": ["6", "8"], '"': ["7", "8"],
  };
  function hollerith(ch) {
    if (ch >= "0" && ch <= "9") return [ch];
    const code = ch.charCodeAt(0);
    if (ch >= "A" && ch <= "I") return ["12", String(code - 64)];
    if (ch >= "J" && ch <= "R") return ["11", String(code - 73)];
    if (ch >= "S" && ch <= "Z") return ["0", String(code - 81)];
    return SPECIAL[ch] || [];
  }

  const card = $("#card");
  const COL_X = (i) => 25.1 + i * 8.7;          // column centers, in hundredths of an inch
  const ROW_Y = (r) => 25 + r * 25;             // row centers
  const holes = [];                              // holes[col][row]
  const interp = [];                             // printed characters along the top
  {
    card.append(svg("path", { class: "stock", d: "M18 0 H737.5 V325 H0 V18 Z" }));
    card.append(svg("rect", { class: "edge-band", x: 0, y: 312, width: 737.5, height: 13 }));
    // COBOL field boundaries printed on the stock
    for (const col of [6, 7, 11, 72]) {
      const x = 25.1 + (col - 0.5) * 8.7;
      card.append(svg("line", { class: "rule", x1: x, y1: 14, x2: x, y2: 308 }));
    }
    for (let i = 0; i < 80; i++) {
      holes.push([]);
      for (let r = 0; r < 12; r++) {
        if (r >= 2) card.append(svg("text", { class: "digit", x: COL_X(i), y: ROW_Y(r) + 2.5 }, ROWS[r]));
        const h = svg("rect", { class: "hole", x: COL_X(i) - 2.75, y: ROW_Y(r) - 6.25, width: 5.5, height: 12.5, rx: 0.8 });
        holes[i].push(h);
      }
      card.append(svg("text", { class: "colnum", x: COL_X(i), y: 92 }, String(i + 1)));
      card.append(svg("text", { class: "colnum", x: COL_X(i), y: 309 }, String(i + 1)));
      const t = svg("text", { class: "interp", x: COL_X(i), y: 11 }, "");
      interp.push(t);
      card.append(t);
    }
    // holes on top of the printing
    holes.forEach((col) => col.forEach((h) => card.append(h)));
    card.append(svg("text", { class: "print-col", x: 400, y: 320.5 }, "COUPLE-RELAY  80 COLUMN  STANDARD"));
  }

  const SEQ_DEFAULT = "000100";
  const ID_FIELD = "CPLRLY01";
  function cardLine(text, seq) {
    const body = text.toUpperCase().slice(0, 65).padEnd(65, " ");
    return (seq + " " + body + ID_FIELD).slice(0, 80);
  }
  let current = " ".repeat(80);
  function setColumn(i, ch, fresh) {
    const rows = new Set(hollerith(ch));
    holes[i].forEach((h, r) => {
      const on = rows.has(ROWS[r]);
      h.classList.toggle("on", on);
      if (fresh && on) { h.classList.remove("fresh"); void h.getBoundingClientRect(); h.classList.add("fresh"); }
    });
    interp[i].textContent = ch === " " ? "" : ch;
  }
  function renderCard(line, freshCols = new Set()) {
    for (let i = 0; i < 80; i++) {
      if (line[i] !== current[i] || freshCols.has(i)) setColumn(i, line[i], freshCols.has(i));
    }
    current = line;
  }
  async function punchIn(line) {
    if (reduceMotion) { renderCard(line); return; }
    for (let i = 0; i < 80; i++) {
      if (line[i] !== " ") { setColumn(i, line[i], true); await wait(26); }
    }
    current = line;
  }

  // keypunch sound, opt-in
  let audio = null, soundOn = false;
  function clack() {
    if (!soundOn) return;
    audio = audio || new (window.AudioContext || window.webkitAudioContext)();
    const len = Math.floor(audio.sampleRate * 0.035);
    const buf = audio.createBuffer(1, len, audio.sampleRate);
    const d = buf.getChannelData(0);
    for (let i = 0; i < len; i++) d[i] = (Math.random() * 2 - 1) * Math.pow(1 - i / len, 3);
    const src = audio.createBufferSource(); src.buffer = buf;
    const bp = audio.createBiquadFilter(); bp.type = "bandpass"; bp.frequency.value = 1800; bp.Q.value = 0.8;
    const g = audio.createGain(); g.gain.value = 0.55;
    src.connect(bp).connect(g).connect(audio.destination);
    src.start();
  }
  const soundBtn = $("#sound-toggle");
  soundBtn.addEventListener("click", () => {
    soundOn = !soundOn;
    soundBtn.setAttribute("aria-pressed", String(soundOn));
    soundBtn.textContent = "Keypunch sound: " + (soundOn ? "on" : "off");
    if (soundOn) clack();
  });

  const cardInput = $("#card-input");
  cardInput.addEventListener("input", () => {
    const v = cardInput.value;
    const line = v.trim() ? cardLine(v, "000200") : cardLine(DEFAULT_CARD, SEQ_DEFAULT);
    const changed = new Set();
    for (let i = 0; i < 80; i++) if (line[i] !== current[i]) changed.add(i);
    renderCard(line, reduceMotion ? new Set() : changed);
    if (changed.size) clack();
  });

  const DEFAULT_CARD = 'MOVE "LONG DAY. TEA, PLEASE." TO WS-MESSAGE.';

  /* ---------------------------------------------------------------- opening sequence */
  (async () => {
    if (!reduceMotion) {
      await wait(250);
      for (const c of cells) { c.classList.remove("pending"); c.classList.add("inked"); await wait(32); }
      await wait(200);
    }
    await punchIn(cardLine(DEFAULT_CARD, SEQ_DEFAULT));
  })();

  /* ---------------------------------------------------------------- simulator */
  const enc = new TextEncoder();
  const bytes = (s) => enc.encode(s).length;
  const pad0 = (n, w) => String(n).padStart(w, "0");
  function isoLocal(d = new Date()) {
    const off = -d.getTimezoneOffset();
    const sign = off >= 0 ? "+" : "-";
    const p = (n) => pad0(Math.abs(n), 2);
    return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}T${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())}${sign}${p(Math.trunc(off / 60))}:${p(off % 60)}`;
  }

  const records = [];
  let rpcId = 0;

  function makeRecord(id, from, to, ts, args) {
    // same member order the server writes: message, mood, wants, urgency, about
    let frag = '"message":' + JSON.stringify(args.message);
    for (const k of ["mood", "wants", "urgency", "about"]) if (args[k]) frag += `,"${k}":` + JSON.stringify(args[k]);
    const parts = {
      id: pad0(id, 8),
      from: from.padEnd(16, " "),
      to: to.padEnd(16, " "),
      ts,
      len: pad0(bytes(frag), 5),
      json: frag,
    };
    return { id, from, to, ts, frag, parts, line: Object.values(parts).join("") };
  }

  const listing = $("#listing");
  const listingEmpty = $("#listing-empty");
  const recCount = $(".rec-count");
  const wireReq = $("#wire-req");
  const wireRes = $("#wire-res");
  const trace = $("#trace");

  function showTrace(lines) {
    trace.textContent = "";
    lines.forEach((l) => trace.append(el("li", {}, l)));
  }
  function showWire(req, res) {
    wireReq.textContent = JSON.stringify(req, null, 2);
    wireRes.textContent = JSON.stringify(res);
  }
  function printRecord(rec) {
    listingEmpty.hidden = true;
    const li = el("li", { class: "new" }, rec.line);
    listing.append(li);
    recCount.textContent = records.length + (records.length === 1 ? " record" : " records");
    renderAnatomy(rec, true);
  }

  const CHIP_SETS = {
    mood: ["tired", "angry", "stressed", "sad", "happy"],
    wants: ["space", "talk", "help", "acknowledge", "nothing"],
    urgency: ["now", "tonight", "whenever"],
  };

  function suggestion(note, peer) {
    const P = peer.charAt(0).toUpperCase() + peer.slice(1);
    const by = {
      space: `${P} asked for space. Send one short line so ${P} knows the note landed, something like "Got it. I'm around whenever you're ready." Then actually give the room.`,
      talk: `${P} wants to talk. Offer a real time instead of "we should talk": "After the kids are down, couch, phones away?" Listen first and hold the fixes.`,
      help: `${P} could use a hand. Pick the most concrete thing you can take off their plate and do it before being asked twice.`,
      acknowledge: `${P} mostly wants to be heard. Say it back ("Sounds like today took everything you had") and skip the advice.`,
      nothing: `Just a heads-up from ${P}. Nothing to do except know it.`,
    };
    let s = by[note.wants] || `Read it twice, then ask ${P} what would help most right now.`;
    if (note.urgency === "now") s = "Soon, not later. " + s;
    if (note.urgency === "tonight") s += " Tonight is the window.";
    return s;
  }

  function buildSide(side) {
    const me = side.dataset.me, peer = side.dataset.peer, client = side.dataset.client;
    const state = { me, peer, client, lastSeen: 0, shown: 0, chips: { mood: "", wants: "", urgency: "" } };
    const compose = $(".compose", side);
    const inbox = $(".inbox", side);
    const taId = `msg-${me}`;

    compose.append(el("label", { for: taId }, `What ${me} tells ${client}`));
    const ta = el("textarea", { id: taId, rows: "4", placeholder: me === "grace" ? "Type how the day went." : `Reply to ${peer}, or check the inbox first.` });
    if (me === "grace") ta.value = "Rough day. The dishwasher flooded and I'm done.";
    compose.append(ta);

    for (const [group, values] of Object.entries(CHIP_SETS)) {
      const gid = `${me}-${group}`;
      compose.append(el("span", { class: "field-label", id: gid }, group));
      const wrap = el("div", { class: "chips", role: "group", "aria-labelledby": gid });
      for (const v of values) {
        const b = el("button", { type: "button", class: "chip", "aria-pressed": "false" }, v);
        b.addEventListener("click", () => {
          const on = state.chips[group] !== v;
          state.chips[group] = on ? v : "";
          $$(".chip", wrap).forEach((c) => c.setAttribute("aria-pressed", String(c.textContent === state.chips[group])));
        });
        wrap.append(b);
      }
      compose.append(wrap);
    }
    if (me === "grace") {
      Object.assign(state.chips, { mood: "tired", wants: "help", urgency: "tonight" });
      $$(".chip", compose).forEach((c) => {
        if (Object.values(state.chips).includes(c.textContent)) c.setAttribute("aria-pressed", "true");
      });
    }

    const actions = el("div", { class: "actions" });
    const send = el("button", { type: "button", class: "key key-primary key-small" }, "Send note");
    const check = el("button", { type: "button", class: "key key-small" }, "Check inbox");
    actions.append(send, check);
    compose.append(actions);
    const err = el("p", { class: "error", role: "status" });
    compose.append(err);

    send.addEventListener("click", () => {
      err.textContent = "";
      const args = { message: ta.value };
      for (const k of ["mood", "wants", "urgency"]) if (state.chips[k]) args[k] = state.chips[k];
      const req = { jsonrpc: "2.0", id: ++rpcId, method: "tools/call", params: { name: "post_message", arguments: args } };
      const reqBytes = bytes(JSON.stringify(req));
      const head = [
        `READ-REQUEST     POST /mcp/<${me}-token>, ${reqBytes} bytes`,
        `IDENTIFY-CALLER  ME=${me} PEER=${peer}`,
        `HANDLE-RPC       method "tools/call", id ${req.id}`,
        `DO-TOOLS-CALL    tool "post_message"`,
      ];
      const escapedLen = bytes(JSON.stringify(args.message)) - 2;
      if (!args.message || escapedLen > 4000) {
        const text = !args.message ? "message is required" : "message is too long";
        const res = { jsonrpc: "2.0", id: req.id, result: { content: [{ type: "text", text }], isError: true } };
        showWire(req, res);
        showTrace([...head, `DO-POST          ${text}`, `SEND-RESPONSE    200 OK, ${bytes(JSON.stringify(res))} bytes, isError true`]);
        err.textContent = text.charAt(0).toUpperCase() + text.slice(1) + ".";
        return;
      }
      const id = records.length + 1;
      const rec = makeRecord(id, me, peer, isoLocal(), args);
      records.push(rec);
      const sc = { ok: true, id, from: me, to: peer, at: rec.ts };
      const res = { jsonrpc: "2.0", id: req.id, result: { content: [{ type: "text", text: JSON.stringify(sc) }], structuredContent: sc, isError: false } };
      showWire(req, res);
      showTrace([
        ...head,
        `FIND-LAST-ID     ${id - 1}`,
        `WRITE MSG-REC    ${pad0(id, 8)} ${me} -> ${peer}, ${rec.line.length} chars`,
        `SEND-RESPONSE    200 OK, ${bytes(JSON.stringify(res))} bytes`,
      ]);
      printRecord(rec);
      ta.value = "";
      err.textContent = `Sent note ${id} to ${peer}.`;
    });

    check.addEventListener("click", () => {
      const args = state.lastSeen ? { since_id: state.lastSeen } : {};
      const req = { jsonrpc: "2.0", id: ++rpcId, method: "tools/call", params: { name: "read_messages", arguments: args } };
      const matches = records.filter((r) => r.to === me && r.id > state.lastSeen);
      const skip = Math.max(0, matches.length - 10);
      const shown = matches.slice(skip);
      const messages = shown.map((r) => Object.assign({ id: r.id, from: r.from, to: r.to, at: r.ts }, JSON.parse("{" + r.frag + "}")));
      const latest = matches.length ? matches[matches.length - 1].id : 0;
      const sc = { for: me, box: "inbox", messages, older_not_shown: skip, latest_id: latest };
      const res = { jsonrpc: "2.0", id: req.id, result: { content: [{ type: "text", text: JSON.stringify(sc) }], structuredContent: sc, isError: false } };
      showWire(req, res);
      showTrace([
        `READ-REQUEST     POST /mcp/<${me}-token>, ${bytes(JSON.stringify(req))} bytes`,
        `IDENTIFY-CALLER  ME=${me} PEER=${peer}`,
        `DO-TOOLS-CALL    tool "read_messages"`,
        `DO-READ          box inbox, since_id ${state.lastSeen}, limit 10`,
        `PASS 1           ${matches.length} matching record${matches.length === 1 ? "" : "s"}`,
        `PASS 2           emitted ${messages.length}, skipped ${skip}`,
        `SEND-RESPONSE    200 OK, ${bytes(JSON.stringify(res))} bytes`,
      ]);
      renderInbox(messages);
      if (latest) state.lastSeen = latest;
    });

    function renderInbox(messages) {
      $$(".empty, .suggest", inbox).forEach((n) => n.remove());
      if (!messages.length) {
        inbox.prepend(el("p", { class: "empty" }, state.shown
          ? `No new notes from ${peer} since note ${state.lastSeen}.`
          : `Nothing from ${peer} yet. Send a note from the other card, then check again.`));
        return;
      }
      for (const m of messages) {
        const note = el("article", { class: "note" });
        note.append(el("p", { class: "meta" }, `Note ${m.id} from ${m.from}, ${m.at.slice(11, 16)}`));
        const tags = el("div", { class: "tags" });
        for (const k of ["mood", "wants", "urgency"]) if (m[k]) tags.append(el("span", { class: "tag" }, `${k}: ${m[k]}`));
        if (tags.childElementCount) note.append(tags);
        note.append(el("p", { class: "msg" }, m.message));
        inbox.append(note);
        state.shown++;
      }
      const last = messages[messages.length - 1];
      const box = el("div", { class: "suggest" });
      box.append(el("h4", {}, `${client} might suggest`), el("p", {}, suggestion(last, peer)));
      inbox.append(box);
    }
  }
  $$(".side").forEach(buildSide);

  /* ---------------------------------------------------------------- record anatomy */
  const strip = $("#record-strip");
  const recSource = $("#rec-source");
  const table = $("#layout-table");
  const FIELD_NAMES = { id: "id", from: "from", to: "to", ts: "timestamp", len: "length", json: "fields" };

  function renderAnatomy(rec, live) {
    strip.textContent = "";
    const total = rec.line.length;
    let tens = "", units = "";
    for (let i = 1; i <= total; i++) {
      tens += i % 10 === 0 ? String(Math.floor(i / 10) % 10) : " ";
      units += String(i % 10);
    }
    strip.append(el("span", { class: "rruler" }, tens), el("span", { class: "rruler" }, units));
    const line = el("span", { class: "rline" });
    for (const [f, text] of Object.entries(rec.parts)) {
      line.append(el("span", { class: "fld", "data-f": f, title: FIELD_NAMES[f] }, text));
    }
    strip.append(line);
    recSource.textContent = live
      ? `This is note ${rec.id}, the one you just sent in the simulator.`
      : "This is a sample record; send a note in the simulator and yours shows up here.";
  }
  function highlight(f, on) {
    $$(`.fld[data-f="${f}"]`, strip).forEach((n) => n.classList.toggle("hl", on));
    $$(`tr[data-f="${f}"]`, table).forEach((n) => n.classList.toggle("hl", on));
  }
  $$("tbody tr", table).forEach((tr) => {
    tr.tabIndex = 0;
    const f = tr.dataset.f;
    tr.addEventListener("mouseenter", () => highlight(f, true));
    tr.addEventListener("mouseleave", () => highlight(f, false));
    tr.addEventListener("focus", () => highlight(f, true));
    tr.addEventListener("blur", () => highlight(f, false));
  });
  strip.addEventListener("mouseover", (e) => { const f = e.target.closest(".fld"); if (f) highlight(f.dataset.f, true); });
  strip.addEventListener("mouseout", (e) => { const f = e.target.closest(".fld"); if (f) highlight(f.dataset.f, false); });

  renderAnatomy(makeRecord(1, "grace", "jean", "2026-12-05T19:14:45-08:00",
    { message: "Rough day. The dishwasher flooded and I'm done.", mood: "tired", wants: "help", urgency: "tonight" }), false);

  /* ---------------------------------------------------------------- copy */
  $$(".copy").forEach((b) => {
    b.addEventListener("click", async () => {
      const text = $("#" + b.dataset.copy).innerText;
      try {
        await navigator.clipboard.writeText(text);
        b.textContent = "Copied";
      } catch {
        b.textContent = "Select and copy";
      }
      setTimeout(() => { b.textContent = "Copy"; }, 1600);
    });
  });
})();
