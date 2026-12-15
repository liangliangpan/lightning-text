// 程序化高清贴图：全部用 Canvas 现场绘制，不依赖任何外部图片素材
(function () {
  const SM = (window.SM = window.SM || {});
  const T = (SM.T = {});

  function cv(w, h, draw) { const c = document.createElement('canvas'); c.width = w; c.height = h; if (draw) draw(c); return c; }
  function rr(g, x, y, w, h, r) {
    g.beginPath(); g.moveTo(x + r, y); g.arcTo(x + w, y, x + w, y + h, r); g.arcTo(x + w, y + h, x, y + h, r);
    g.arcTo(x, y + h, x, y, r); g.arcTo(x, y, x + w, y, r); g.closePath();
  }
  function circ(g, x, y, r) { g.beginPath(); g.arc(x, y, r, 0, Math.PI * 2); }
  function speckle(g, S, n, a) {
    for (let i = 0; i < n; i++) {
      g.fillStyle = Math.random() < 0.5 ? 'rgba(255,255,255,' + a + ')' : 'rgba(0,0,0,' + a + ')';
      g.fillRect(Math.random() * S, Math.random() * S, S * 0.008, S * 0.008);
    }
  }
  function tex(c, rep) {
    const t = new THREE.CanvasTexture(c);
    t.colorSpace = THREE.SRGBColorSpace; t.anisotropy = 8;
    if (rep) { t.wrapS = t.wrapT = THREE.RepeatWrapping; }
    return t;
  }
  // 错缝砌块：rows 行 × cols 列，带高光/阴影/描边
  function stones(g, S, rows, cols, stagger, colors, outline, mortar) {
    g.fillStyle = mortar; g.fillRect(0, 0, S, S);
    const bh = S / rows, bw = S / cols, gap = S * 0.024;
    for (let r = 0; r < rows; r++) for (let c = -1; c < cols; c++) {
      const off = r % 2 && stagger ? bw / 2 : 0;
      const x = c * bw + off + gap / 2, y = r * bh + gap / 2, w = bw - gap, h = bh - gap;
      const col = colors[(((r * 3 + c * 5) % colors.length) + colors.length) % colors.length];
      const gr = g.createLinearGradient(0, y, 0, y + h);
      gr.addColorStop(0, col[0]); gr.addColorStop(1, col[1]);
      g.fillStyle = gr; rr(g, x, y, w, h, S * 0.03); g.fill();
      g.fillStyle = 'rgba(255,255,255,0.24)'; rr(g, x + S * 0.02, y + S * 0.014, w - S * 0.04, h * 0.13, S * 0.02); g.fill();
      g.fillStyle = 'rgba(0,0,0,0.26)'; rr(g, x + S * 0.02, y + h * 0.8, w - S * 0.04, h * 0.15, S * 0.02); g.fill();
      g.lineWidth = S * 0.018; g.strokeStyle = outline; rr(g, x, y, w, h, S * 0.03); g.stroke();
    }
  }
  function cracks(g, S, color) {
    g.strokeStyle = color; g.lineWidth = S * 0.012; g.lineCap = 'round';
    const seeds = [[0.18, 0.2, 0.3, 0.34, 0.26, 0.46], [0.62, 0.14, 0.7, 0.3, 0.82, 0.36], [0.4, 0.66, 0.5, 0.78, 0.44, 0.92], [0.84, 0.6, 0.9, 0.74, 0.96, 0.8]];
    for (const s of seeds) {
      g.beginPath(); g.moveTo(s[0] * S, s[1] * S); g.lineTo(s[2] * S, s[3] * S); g.lineTo(s[4] * S, s[5] * S); g.stroke();
    }
  }
  function bevel(g, S, light, dark, t) {
    g.fillStyle = light; g.fillRect(0, 0, S, S * t); g.fillRect(0, 0, S * t, S);
    g.fillStyle = dark; g.fillRect(0, S * (1 - t), S, S * t); g.fillRect(S * (1 - t), 0, S * t, S);
  }
  function rivets(g, S) {
    for (const p of [[0.13, 0.13], [0.87, 0.13], [0.13, 0.87], [0.87, 0.87]]) {
      g.fillStyle = 'rgba(70,30,0,0.9)'; circ(g, p[0] * S, p[1] * S, S * 0.036); g.fill();
      g.fillStyle = 'rgba(255,255,255,0.6)'; circ(g, (p[0] - 0.009) * S, (p[1] - 0.009) * S, S * 0.015); g.fill();
    }
  }

  T.init = function () {
    const S = 512, K = (T.k = {});
    const warm = [['#e67830', '#b84c10'], ['#dc6a24', '#a8420c'], ['#ee8a40', '#c25816']];
    const cool = [['#6a88ea', '#3348ac'], ['#5a78dc', '#2a3c9c'], ['#7a98f4', '#3e54b8']];
    K.groundOver = tex(cv(S, S, c => { const g = c.getContext('2d'); stones(g, S, 2, 2, true, warm, '#2c0e02', '#7a2c08'); cracks(g, S, '#2c0e02'); speckle(g, S, 500, 0.08); }), true);
    K.groundUnder = tex(cv(S, S, c => { const g = c.getContext('2d'); stones(g, S, 2, 2, true, cool, '#0a1030', '#161e5c'); cracks(g, S, '#0a1030'); speckle(g, S, 500, 0.08); }), true);
    K.brick = tex(cv(S, S, c => { const g = c.getContext('2d'); stones(g, S, 4, 2, true, [['#ea6c2a', '#b6460c'], ['#de5e1e', '#a63e08']], '#2c0e02', '#f6c89c'); speckle(g, S, 400, 0.07); }));
    K.brickUnder = tex(cv(S, S, c => { const g = c.getContext('2d'); stones(g, S, 4, 2, true, [['#6c8cec', '#344aae'], ['#5c7ade', '#2c3e9e']], '#0a1030', '#b8c8f8'); speckle(g, S, 400, 0.07); }));
    K.question = tex(cv(S, S, c => {
      const g = c.getContext('2d'), gr = g.createLinearGradient(0, 0, 0, S);
      gr.addColorStop(0, '#ffd058'); gr.addColorStop(1, '#f08c1a'); g.fillStyle = gr; g.fillRect(0, 0, S, S);
      bevel(g, S, 'rgba(255,255,255,0.6)', 'rgba(120,50,0,0.8)', 0.05);
      g.strokeStyle = '#5a2600'; g.lineWidth = S * 0.03; g.strokeRect(S * 0.015, S * 0.015, S * 0.97, S * 0.97);
      rivets(g, S);
      g.font = '900 ' + S * 0.74 + 'px "Arial Black",Arial,sans-serif'; g.textAlign = 'center'; g.textBaseline = 'middle';
      g.fillStyle = '#5a2600'; g.fillText('?', S * 0.545, S * 0.565);
      g.fillStyle = '#fff8e0'; g.fillText('?', S * 0.515, S * 0.53);
    }));
    K.used = tex(cv(S, S, c => {
      const g = c.getContext('2d'), gr = g.createLinearGradient(0, 0, 0, S);
      gr.addColorStop(0, '#b87434'); gr.addColorStop(1, '#8c4e18'); g.fillStyle = gr; g.fillRect(0, 0, S, S);
      bevel(g, S, 'rgba(255,220,170,0.5)', 'rgba(40,15,0,0.75)', 0.05);
      g.strokeStyle = '#3a1800'; g.lineWidth = S * 0.03; g.strokeRect(S * 0.015, S * 0.015, S * 0.97, S * 0.97);
      rivets(g, S); speckle(g, S, 300, 0.06);
    }));
    const hardTex = (base, inner, light, dark, inDark, inLight, line) => tex(cv(S, S, c => {
      const g = c.getContext('2d');
      g.fillStyle = base; g.fillRect(0, 0, S, S);
      bevel(g, S, light, dark, 0.07);
      g.fillStyle = inner; g.fillRect(S * 0.14, S * 0.14, S * 0.72, S * 0.72);
      bevel2(g, S * 0.14, S * 0.14, S * 0.72, S * 0.72, S * 0.035, inDark, inLight);
      g.strokeStyle = line; g.lineWidth = S * 0.03; g.strokeRect(S * 0.015, S * 0.015, S * 0.97, S * 0.97);
      speckle(g, S, 350, 0.07);
    }));
    K.hard = hardTex('#c0601e', '#d87a34', '#f6a860', '#5c2404', 'rgba(60,20,0,0.55)', 'rgba(255,215,160,0.6)', '#3a1400');
    K.hardUnder = hardTex('#2c44b0', '#3c5ad0', '#9ab4ff', '#10184c', 'rgba(10,16,60,0.6)', 'rgba(190,210,255,0.6)', '#0a1030');
    K.pipe = tex(cv(S, 64, c => {
      const g = c.getContext('2d'), gr = g.createLinearGradient(0, 0, S, 0);
      [[0, '#58c048'], [0.1, '#2a9a2c'], [0.3, '#1e7c20'], [0.5, '#0a4c0e'], [0.72, '#1e7c20'], [0.86, '#58c048'], [0.92, '#c4f4a4'], [0.97, '#58c048'], [1, '#58c048']].forEach(s => gr.addColorStop(s[0], s[1]));
      g.fillStyle = gr; g.fillRect(0, 0, S, 64);
    }));
    K.castle = tex(cv(S, S, c => { const g = c.getContext('2d'); stones(g, S, 4, 2, true, [['#e0b888', '#b88a58'], ['#d8ac7a', '#ac7e4e']], '#3a2410', '#6a4a28'); speckle(g, S, 400, 0.07); }));
    K.flag = tex(cv(256, 192, c => {
      const g = c.getContext('2d');
      g.fillStyle = '#ffffff'; g.fillRect(0, 0, 256, 192);
      g.fillStyle = '#e3222b'; circ(g, 128, 96, 62); g.fill();
      g.fillStyle = '#ffd23a'; g.beginPath();
      for (let i = 0; i < 10; i++) { const a = i * Math.PI / 5 + Math.PI / 2, r = i % 2 ? 20 : 46; const x = 128 + Math.cos(a) * r, y = 96 + Math.sin(a) * r; i ? g.lineTo(x, y) : g.moveTo(x, y); }
      g.closePath(); g.fill();
    }));
    K.shadowBlob = tex(cv(128, 128, c => {
      const g = c.getContext('2d'), gr = g.createRadialGradient(64, 64, 4, 64, 64, 62);
      gr.addColorStop(0, 'rgba(0,0,0,0.55)'); gr.addColorStop(1, 'rgba(0,0,0,0)'); g.fillStyle = gr; g.fillRect(0, 0, 128, 128);
    }));

    const std = o => new THREE.MeshStandardMaterial(o);
    T.mat = {
      brick: std({ map: K.brick, roughness: 0.82 }),
      brickUnder: std({ map: K.brickUnder, roughness: 0.8 }),
      question: std({ map: K.question, roughness: 0.5, emissive: 0xff9a00, emissiveIntensity: 0.12 }),
      used: std({ map: K.used, roughness: 0.8 }),
      hard: std({ map: K.hard, roughness: 0.75 }),
      hardUnder: std({ map: K.hardUnder, roughness: 0.75 }),
      pipeSide: std({ map: K.pipe, roughness: 0.38 }),
      pipeTop: std({ color: 0x06280a, roughness: 1 }),
      castle: std({ map: K.castle, roughness: 0.9 }),
      flag: std({ map: K.flag, side: THREE.DoubleSide, roughness: 0.85 }),
    };
  };
  function bevel2(g, x, y, w, h, t, dark, light) {
    g.fillStyle = dark; g.fillRect(x, y, w, t); g.fillRect(x, y, t, h);
    g.fillStyle = light; g.fillRect(x, y + h - t, w, t); g.fillRect(x + w - t, y, t, h);
  }

  // 地面/天花板是 1×1×D 的长条：正面/侧面/顶面需要不同的 UV 重复
  T.slabMats = function (src, D) {
    const mk = (rx, ry) => {
      const t = src.clone(); t.wrapS = t.wrapT = THREE.RepeatWrapping; t.repeat.set(rx, ry); t.needsUpdate = true;
      return new THREE.MeshStandardMaterial({ map: t, roughness: 0.85 });
    };
    const front = mk(1, 1), side = mk(D, 1), top = mk(1, D);
    return [side, side, top, top, front, front];
  };

  T.sky = function (stops) {
    const c = cv(4, 256), g = c.getContext('2d'), gr = g.createLinearGradient(0, 0, 0, 256);
    stops.forEach((s, i) => gr.addColorStop(i / (stops.length - 1), s));
    g.fillStyle = gr; g.fillRect(0, 0, 4, 256);
    const t = new THREE.CanvasTexture(c); t.colorSpace = THREE.SRGBColorSpace; return t;
  };

  const textCache = {};
  T.text = function (str, color) {
    const key = str + color;
    if (!textCache[key]) {
      const c = cv(256, 96), g = c.getContext('2d');
      g.font = '900 60px "Arial Black",Arial,sans-serif'; g.textAlign = 'center'; g.textBaseline = 'middle';
      g.lineWidth = 10; g.strokeStyle = '#1a0a00'; g.strokeText(str, 128, 50);
      g.fillStyle = color || '#ffffff'; g.fillText(str, 128, 50);
      const t = new THREE.CanvasTexture(c); t.colorSpace = THREE.SRGBColorSpace; textCache[key] = t;
    }
    return textCache[key];
  };
})();
