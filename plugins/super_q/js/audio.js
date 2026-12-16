// WebAudio 合成的音效与原创芯片音乐（旋律为自编，不使用任何原作音乐）
(function () {
  const SM = (window.SM = window.SM || {});
  const A = (SM.audio = { muted: false });
  let ctx = null, master = null, noiseBuf = null;

  A.init = function () {
    if (ctx) { if (ctx.state === 'suspended') ctx.resume(); return; }
    const AC = window.AudioContext || window.webkitAudioContext;
    if (!AC) return;
    try { ctx = new AC(); } catch (e) { return; }
    master = ctx.createGain(); master.gain.value = A.muted ? 0 : 0.5; master.connect(ctx.destination);
    noiseBuf = ctx.createBuffer(1, ctx.sampleRate * 0.5, ctx.sampleRate);
    const d = noiseBuf.getChannelData(0);
    for (let i = 0; i < d.length; i++) d[i] = Math.random() * 2 - 1;
  };
  A.setMuted = function (m) { A.muted = m; if (master) master.gain.value = m ? 0 : 0.5; };

  function tone(type, f0, f1, dur, vol, delay) {
    if (!ctx||A.muted) return;
    const t = ctx.currentTime + (delay || 0), o = ctx.createOscillator(), g = ctx.createGain();
    o.type = type; o.frequency.setValueAtTime(f0, t);
    if (f1 && f1 !== f0) o.frequency.exponentialRampToValueAtTime(f1, t + dur);
    g.gain.setValueAtTime(vol, t); g.gain.exponentialRampToValueAtTime(0.0008, t + dur);
    o.connect(g); g.connect(master); o.start(t); o.stop(t + dur + 0.03);
  }
  function noise(dur, vol, freq, q, delay) {
    if (!ctx||A.muted) return;
    const t = ctx.currentTime + (delay || 0), s = ctx.createBufferSource(), f = ctx.createBiquadFilter(), g = ctx.createGain();
    s.buffer = noiseBuf; f.type = 'bandpass'; f.frequency.value = freq; f.Q.value = q || 1;
    g.gain.setValueAtTime(vol, t); g.gain.exponentialRampToValueAtTime(0.0008, t + dur);
    s.connect(f); f.connect(g); g.connect(master); s.start(t); s.stop(t + dur + 0.03);
  }
  function seq(type, notes, step, vol) { notes.forEach((n, i) => tone(type, n, n, step * 1.6, vol, i * step)); }

  A.sfx = {
    pipe() { seq('triangle',[658,494,370,247,165],0.065,0.23); },
    bell() { seq('sine',[587,880,1175,1760],0.10,0.24); },
    clang() { noise(0.14,0.25,1350,1.1); tone('triangle',490,130,0.26,0.35); },
    alarm(attack) {
      if(attack==='leap'||attack==='slam'||attack==='storm'||attack==='eclipse'){tone('triangle',360,1100,0.4,0.16);return;}
      if(attack==='pair'||attack==='pulse'){
        seq('sine',attack==='pair'?[880,660,880,660]:[880,660],0.095,0.16);return;
      }
      tone('sawtooth',218,342,0.19,0.05);tone('sine',438,650,0.22,0.11,0.19);
    },
    swim() { tone("sine",270,540,0.18,0.12); },
    spring() { tone("triangle",175,1280,0.35,0.22); },
    jump(big) { tone('square', big ? 240 : 330, big ? 700 : 820, 0.2, 0.11); },
    shard(full) {
      seq('sine',full?[659,988,1319,1760,1976,2637]:[659,988,1319],0.075,0.19);
      tone('triangle',330,660,0.32,0.1);
    },
    coin() { tone('square', 988, 988, 0.08, 0.1); tone('square', 1319, 1319, 0.32, 0.1, 0.075); },
    stomp(n=0) {
      tone('square',520,140,0.13,0.12);
      if(n)tone('triangle',[523,659,784,988,1175,1568][Math.min(n,5)],0,0.19,0.26,0.025);
    },
    kick(n=0) { tone('square',760+Math.min(n,5)*180,180+100*Math.min(n,5),0.16,0.11); },
    bump() { tone('triangle', 170, 80, 0.11, 0.35); },
    break() { noise(0.28, 0.4, 900, 0.7); tone('square', 220, 70, 0.18, 0.1); },
    powerup() { seq('square', [392, 494, 587, 784, 988, 1175, 1568], 0.065, 0.1); },
    powerdown() { seq('square', [784, 587, 392, 294, 196], 0.07, 0.1); },
    oneup() { seq('square', [659, 784, 1319, 1047, 1175, 1568], 0.08, 0.1); },
    fire() { tone('square', 950, 260, 0.13, 0.09); },
    die() { seq('square', [494, 698, 698, 659, 587, 523, 392, 262, 330, 262], 0.11, 0.11); },
    flag() { tone('triangle', 196, 1175, 1.0, 0.25); },
    tick() { tone('square', 1568, 1568, 0.04, 0.06); },
    hurry() { seq('square', [880, 880, 880, 880], 0.09, 0.1); },
    firework() { noise(0.35, 0.25, 2200, 0.5); tone('triangle', 1400, 500, 0.3, 0.08); },
    clear() { seq('square', [523, 659, 784, 1047, 784, 1047, 1319, 1568, 1319, 1568, 2093], 0.1, 0.11); },
    gameover() { seq('triangle', [523, 392, 330, 262, 247, 196], 0.22, 0.3); },
    start() { seq('square', [523, 659, 784, 1047], 0.09, 0.1); },
  };

  // ---------- 音乐 ----------
  const SEMI = { C: 0, D: 2, E: 4, F: 5, G: 7, A: 9, B: 11 };
  function freq(n) {
    const m = /^([A-G])(#?)(\d)$/.exec(n), s = SEMI[m[1]] + (m[2] ? 1 : 0);
    return 440 * Math.pow(2, (s - 9) / 12 + (+m[3] - 4));
  }
  function parse(bars) {
    return bars.map(b => {
      const tk = b.trim().split(/\s+/), ev = [];
      for (let i = 0; i < tk.length; i++) {
        if (tk[i] === '-' || tk[i] === '.') continue;
        let len = 1; while (tk[i + len] === '.') len++;
        ev.push({ i, len, v: tk[i] });
      }
      return { ev, n: tk.length };
    });
  }
  const BASS_C = 'C3 - - - G3 - - - C3 - - - G3 - - -', BASS_AM = 'A2 - - - E3 - - - A2 - - - E3 - - -';
  const BASS_F = 'F2 - - - C3 - - - F2 - - - C3 - - -', BASS_G = 'G2 - - - D3 - - - G2 - - - D3 - - -';
  const DRUM = 'k - h - s - h - k - h - s - h h';
  const TRACKS = {
    over: {
      bpm: 138, leadType: 'square', leadVol: 0.055,
      lead: parse([
        'E5 . G5 . C6 . G5 . E5 . G5 . C6 - - -',
        'A5 . C6 . E6 . C6 . A5 . G5 . E5 - - -',
        'F5 . A5 . C6 . A5 . F5 . A5 . C6 - - -',
        'G5 . B5 . D6 . B5 . G5 . F5 . D5 - - -',
        'E5 . G5 . C6 . E6 . D6 . C6 . G5 - - -',
        'C6 . A5 . E5 . A5 . C6 . A5 . E5 - - -',
        'F5 . A5 . C6 . A5 . G5 . B5 . D6 . B5 .',
        'C6 . G5 . E5 . G5 . C6 - - - - - - -',
      ]),
      bass: parse([BASS_C, BASS_AM, BASS_F, BASS_G, BASS_C, BASS_AM, 'F2 - - - C3 - - - G2 - - - D3 - - -', 'C3 - - - G3 - - - C3 - - - - - - -']),
      drum: parse([DRUM]), drumEvery: 1,
    },
    under: {
      bpm: 104, leadType: 'square', leadVol: 0.05,
      lead: parse([
        'A3 - - - C4 - - - E4 - - - A4 - - -',
        'G#3 - - - B3 - - - E4 - - - G#4 - - -',
        'A3 - - - C4 - - - E4 - - - A4 - - -',
        'F3 - - - A3 - - - D4 - - - F4 - - -',
      ]),
      bass: parse([
        'A2 - - - - - E2 - A2 - - - - - E2 -',
        'E2 - - - - - B2 - E2 - - - - - B2 -',
        'A2 - - - - - E2 - A2 - - - - - E2 -',
        'F2 - - - - - C3 - D3 - - - - - A2 -',
      ]),
      drum: parse(['k - - h s - h - k - h - s - h -']), drumEvery: 1,
    },
    star: {
      bpm: 168, leadType: 'square', leadVol: 0.055,
      lead: parse([
        'C6 E6 G6 E6 C6 E6 G6 E6 D6 F6 A6 F6 D6 F6 A6 F6',
        'B5 D6 G6 D6 B5 D6 G6 D6 C6 E6 G6 E6 C6 E6 G6 C7',
      ]),
      bass: parse([
        'C3 - C4 - C3 - C4 - D3 - D4 - D3 - D4 -',
        'G2 - G3 - G2 - G3 - C3 - C4 - C3 - C4 -',
      ]),
      drum: parse(['k h s h k h s h k h s h k h s s']), drumEvery: 1,
    },
  };
  // Two contrasting four-bar phrases per new biome.
  function theme(name,bpm,wave,notes,bass,drums=DRUM) {
    const lead=notes.split('|').map(s=>s.split(' ').map(n=>n==='-'?'- -':n+' .').join(' '));
    TRACKS[name]={bpm,leadType:wave,leadVol:wave==='sine'?0.15:0.062,lead:parse(lead),
      bass:parse(bass),drum:parse([drums]),drumEvery:1};
  }
  theme('sea',84,'sine','A4 - E5 G5 A5 - G5 E5|D5 A4 - C5 F5 - E5 -|G4 B4 D5 - A5 G5 D5 B4|E5 - D5 G4 C5 - - -',
    [BASS_AM,BASS_F,BASS_G,BASS_C],'- - h - - - - - k - - - - - h -');
  theme('sky',146,'triangle','G5 C6 - E6 D6 - C6 G5|A5 - E5 A5 C6 E6 - -|F5 C6 - A5 G5 A5 C6 -|D6 - B5 G5 D5 G5 - -',
    [BASS_C,BASS_AM,BASS_F,BASS_G]);
  theme('keep',112,'triangle','A3 E4 A4 - G4 E4 C4 E4|F3 C4 G4 F4 - E4 C4 A3|G3 D4 G4 - D4 G4 B4 D5|E4 - G#4 B4 E5 - E4 -',
    [BASS_AM,BASS_F,BASS_G,'E2 - - - B2 - - - E2 - E2 - B2 - - -']);
  theme('guard',154,'square','A3 A3 E4 A4 C5 - E4 D4|A3 E4 - A4 D5 C5 G4 -|F3 A3 F4 A3 C5 F4 - E4|G3 D4 B4 A4 G4 E4 D4 G3',
    [BASS_AM,BASS_AM,BASS_F,BASS_G],'k h k - s - h h k - k - s h h -');
  theme('vault',128,'sine','C6 - E6 G6 - C6 G5 E5|F5 A5 C6 - G5 B5 D6 -',[BASS_C,BASS_F]);
  let cur = null, step = 0, nextT = 0, timer = null, speed = 1;
  function noteAt(track, s) {
    const bar = track[Math.floor(s / 16) % track.length], i = s % 16;
    for (const e of bar.ev) if (e.i === i) return e;
    return null;
  }
  function schedule() {
    if (!ctx || !cur) return;
    const sd = 60 / cur.bpm / 4 / speed;
    if (nextT < ctx.currentTime-0.24) nextT=ctx.currentTime;
    while (nextT < ctx.currentTime + 0.18) {
      const s = step, delay = Math.max(0, nextT - ctx.currentTime);
      const l = noteAt(cur.lead, s); if (l) tone(cur.leadType, freq(l.v), 0, l.len * sd * 0.92, cur.leadVol, delay);
      const b = noteAt(cur.bass, s); if (b) tone('triangle', freq(b.v), 0, b.len * sd * 0.9, 0.16, delay);
      if (s % (16 * cur.drumEvery) < 16) {
        const d = noteAt(cur.drum, s);
        if (d) {
          if (d.v === 'k') { tone('sine', 150, 45, 0.12, 0.32, delay); }
          else if (d.v === 's') noise(0.12, 0.16, 1800, 0.6, delay);
          else if (d.v === 'h') noise(0.04, 0.07, 7000, 1.2, delay);
        }
      }
      nextT += sd; step++;
    }
  }
  A.music = function (name, spd) {
    speed = spd || 1;
    if (!ctx) { A.pending = name; return; }
    if (timer) { clearInterval(timer); timer = null; }
    cur = TRACKS[name] || null; step = 0;
    if (cur) { nextT = ctx.currentTime + 0.08; timer = setInterval(schedule, 40); }
  };
  A.stopMusic = function () { if (timer) clearInterval(timer); timer = null; cur = null; };
  A.setSpeed = function (s) { speed = s; };
  A.resumePending = function () { if (A.pending) { const n = A.pending; A.pending = null; A.music(n, speed); } };
})();
