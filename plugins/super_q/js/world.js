// 渲染器、场景、关卡搭建、碰撞与粒子
(function () {
  const SM = (window.SM = window.SM || {}), T = SM.T, M = SM.M;
  const W = (SM.W = {});
  const EPS = 1e-4, DEPTH = 4;
  let scene, camera, renderer, sun, hemi, playerLight;
  const parts = [], pops = [], bumps = [];
  const PG = { box: new THREE.BoxGeometry(0.24, 0.24, 0.24), sph: new THREE.SphereGeometry(0.1, 10, 8) };
  const pmats = {};
  function pmat(c) { return pmats[c] || (pmats[c] = new THREE.MeshStandardMaterial({ color: c, roughness: 0.6, emissive: c, emissiveIntensity: 0.3 })); }

  // Dispose only level-local resources. Shared primitives and textures live for the page.
  const shared = new Set(Object.values(M.G));
  W.release = root => {
    root.removeFromParent();
    const owned=new Set();
    root.traverse(o=>{
      if(o.isInstancedMesh) owned.add(o);
      if(o.geometry && !shared.has(o.geometry)) owned.add(o.geometry);
      for(const m of [].concat(o.material||[])){
        if(shared.has(m)) continue;
        owned.add(m);
        if(m.map && !shared.has(m.map)) owned.add(m.map);
      }
    });
    for(const resource of owned)resource.dispose();
  };
  W.init = function (canvas) {
    renderer = new THREE.WebGLRenderer({ canvas, antialias: true, powerPreference: 'high-performance' });
    renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2));
    renderer.shadowMap.enabled = true; renderer.shadowMap.type = THREE.PCFShadowMap;
    renderer.toneMapping = THREE.NeutralToneMapping; renderer.toneMappingExposure = 1.0;
    scene = new THREE.Scene();
    camera = new THREE.PerspectiveCamera(40, 16 / 9, 0.5, 500);
    hemi = new THREE.HemisphereLight(0xe8f6ff, 0x9a7a50, 1.15); scene.add(hemi);
    sun = new THREE.DirectionalLight(0xfff1d6, 2.6); sun.castShadow = true;
    sun.shadow.mapSize.set(2048, 2048);
    const sc = sun.shadow.camera; sc.left = -24; sc.right = 24; sc.top = 20; sc.bottom = -16; sc.near = 1; sc.far = 90;
    sun.shadow.bias = -0.0005; sun.shadow.normalBias = 0.03;
    scene.add(sun); scene.add(sun.target);
    playerLight = new THREE.PointLight(0xffd9a0, 0, 14, 1.6); scene.add(playerLight);
    W.scene = scene; W.camera = camera; W.renderer = renderer;
    for(const resource of [...Object.values(T.mat),...Object.values(T.k)])shared.add(resource);
    W.time=0;
    W.cover=SM.scenery.cover(); scene.add(W.cover);
    W.resize(); window.addEventListener('resize', W.resize);
  };
  W.resize = function () {
    const w = window.innerWidth, h = window.innerHeight;
    W.resizePending=true; renderer.setSize(w, h, false); camera.aspect = w / h; camera.updateProjectionMatrix();
    W.dist = Math.min(28, Math.max(16.3, 9.5 / (Math.tan((camera.fov * Math.PI) / 360) * camera.aspect)));
    if (W.level) setFog();
    W.halfW = W.dist * Math.tan((camera.fov * Math.PI) / 360) * camera.aspect;
  };
  function setFog() {
    scene.fog.near=W.dist+3; scene.fog.far=W.dist+58;
  }
  W.applyTheme = function (theme) {
    const [top,mid,base]=SM.scenery.palette[theme];
    const dark=['under','keep','sea','storm'].includes(theme);
    scene.background?.dispose();
    scene.background=T.sky([top,mid,base]);
    scene.fog=new THREE.Fog(mid,20,120); setFog();
    hemi.color.set(dark?0xcddaff:0xe8f6ff); hemi.groundColor.set(dark?0x453957:0xa88462);
    hemi.intensity=dark?1.27:1.53;
    sun.color.set(theme==='dusk'?0xffd9ae:dark?0xdbedff:0xfff5e2);
    sun.intensity=dark?1.85:2.72; playerLight.intensity=dark?16:0;
  };
  W.buildLevel = function (L) {
    if(W.lg) W.release(W.lg);
    for(const p of parts) scene.remove(p.m);
    for(const p of pops){scene.remove(p.s);p.s.material.dispose();}
    parts.length=pops.length=bumps.length=0;
    const g = (W.lg = new THREE.Group()); scene.add(g);
    W.level = L; W.tiles = L.t; W.w = L.w; W.H = L.H;
    const under = ['under','keep','sea','storm'].includes(L.theme);
    W.applyTheme(L.theme);


    const ground = [], ceil = [], hard = [];
    for (let ty = 0; ty < L.H; ty++) for (let c = 0; c < L.w; c++) {
      const t = L.t[ty * L.w + c]; if (!t) continue;
      if (t.type === 'ground') ground.push([c, ty]); else if (t.type === 'ceil') ceil.push([c, ty]); else if (t.type === 'hard') hard.push([c, ty]);
    }
    const m4 = new THREE.Matrix4();
    const slab = (list, mats) => {
      if (!list.length) return;
      const im = new THREE.InstancedMesh(new THREE.BoxGeometry(1, 1, DEPTH), mats, list.length);
      list.forEach((p, i) => { m4.makeTranslation(p[0] + 0.5, p[1] + 0.5, 0.5 - DEPTH / 2); im.setMatrixAt(i, m4); });
      im.castShadow = im.receiveShadow = true; g.add(im);
    };
    slab(ground, T.slabMats(under ? T.k.groundUnder : T.k.groundOver, DEPTH));
    slab(ceil, T.slabMats(under ? T.k.brickUnder : T.k.brick, DEPTH));
    if (hard.length) {
      const im = new THREE.InstancedMesh(new THREE.BoxGeometry(1, 1, 1), under ? T.mat.hardUnder : T.mat.hard, hard.length);
      hard.forEach((p, i) => { m4.makeTranslation(p[0] + 0.5, p[1] + 0.5, 0); im.setMatrixAt(i, m4); });
      im.castShadow = im.receiveShadow = true; g.add(im);
    }
    const cube = new THREE.BoxGeometry(1, 1, 1);
    for (let ty = 0; ty < L.H; ty++) for (let c = 0; c < L.w; c++) {
      const t = L.t[ty * L.w + c]; if (!t || (t.type !== 'brick' && t.type !== 'q')) continue;
      const m = new THREE.Mesh(cube, t.type === 'q' ? T.mat.question : under ? T.mat.brickUnder : T.mat.brick);
      m.position.set(c + 0.5, ty + 0.5, 0); m.castShadow = m.receiveShadow = true; g.add(m);
      t.mesh = m; t.by = ty + 0.5;
    }
    for (const p of L.pipes) {
      const m=M.pipe(p.h);
      if(p.side){ m.rotation.z=Math.PI/2; m.position.set(p.x+p.h,L.G+1,0); }
      else m.position.set(p.x+1,L.G,0);
      g.add(m);
    }

    // 旗杆与城堡
    const pole = (W.pole = M.flagpole(7.5)); pole.position.set(L.flagX + 0.5, L.G + 1, 0); g.add(pole);
    const castle = M.castle(); castle.position.set(L.castleX, L.G, 0); g.add(castle);

    W.environment=SM.scenery.build(L,g,ground);
  };

  // ---------- 碰撞 ----------
  W.tileAt = function (c, ty) {
    const tile=c < 0 || c >= W.w || ty < 0 || ty >= W.H ? null : W.tiles[ty * W.w + c];
    return tile?.type==='gate'&&SM.E.p.unlockedGate?null:tile;
  };
  W.solidAt = function (c, ty) { if (c < 0 || c >= W.w) return true; if (ty < 0 || ty >= W.H) return false; return !!W.tileAt(c,ty); };
  function hits(x, y, w, h) {
    const x0 = Math.floor(x - w / 2 + EPS), x1 = Math.floor(x + w / 2 - EPS), y0 = Math.floor(y + EPS), y1 = Math.floor(y + h - EPS);
    for (let r = y0; r <= y1; r++) for (let c = x0; c <= x1; c++) if (W.solidAt(c, r)) return true;
    return false;
  }
  W.canStand = e => !hits(e.x,e.y,e.w,1.62);
  W.reveal = (e,dy) => {
    const top=e.y+e.h;
    for(const secret of W.level.hidden){
      if(secret.found||Math.abs(e.x-secret.x-0.5)>=0.5+e.w/2||top>secret.y||top+dy<secret.y)continue;
      secret.found=true;
      const m=M.add(W.lg,M.G.box,T.mat.question,secret.x+0.5,secret.y+0.5,0);
      W.level.set(secret.x,secret.y,{type:'q',mesh:m,by:m.position.y,content:secret.content});
    }
  };
  W.moveX = function (e, dx) {
    if (!dx) return false;
    const nx = e.x + dx;
    if (!hits(nx, e.y, e.w, e.h)) { e.x = nx; return false; }
    if (dx > 0) e.x = Math.floor(nx + e.w / 2 - EPS) - e.w / 2 - EPS;
    else e.x = Math.floor(nx - e.w / 2 + EPS) + 1 + e.w / 2 + EPS;
    return true;
  };
  W.moveY = function (e, dy) {
    if (!dy) return false;
    const ny = e.y + dy;
    if (!hits(e.x, ny, e.w, e.h)) { e.y = ny; return false; }
    if (dy > 0) e.y = Math.floor(ny + e.h - EPS) - e.h - EPS;
    else e.y = Math.floor(ny + EPS) + 1 + EPS;
    return true;
  };
  W.overlap = function (a, b) { return Math.abs(a.x - b.x) < (a.w + b.w) / 2 && a.y < b.y + b.h && a.y + a.h > b.y; };

  // ---------- 顶砖 ----------
  W.hitTile = function (c, ty) {
    const t = W.tileAt(c, ty); if (!t) return;
    const x = c + 0.5, A = SM.audio;
    if (t.type === 'brick') {
      if (t.content) { t.type = 'used'; t.mesh.material = T.mat.used; W.bump(t); SM.E.spawnItem({ kind: t.content, x, y: ty, starter:t.starter }); A.sfx.bump(); }
      else if(!SM.E.p.power){ W.bump(t); A.sfx.bump(); }
      else { W.tiles[ty * W.w + c] = null; W.lg.remove(t.mesh); W.debris(x, ty + 0.5); A.sfx.break(); SM.G.addScore(50); }
    } else if (t.type === 'q') {
      t.type = 'used'; t.mesh.material = T.mat.used; W.bump(t);
      if (t.content === 'coin') { SM.E.spawnItem({ kind: 'popcoin', x, y: ty + 1 }); A.sfx.coin(); SM.G.addCoin(); SM.G.addScore(200); }
      else { SM.E.spawnItem({ kind: t.content, x, y: ty, starter:t.starter }); A.sfx.bump(); }
    } else A.sfx.bump();
    SM.E.bumpAbove(c, ty);
  };
  W.bump = function (t) { if (t.mesh && !bumps.some(b => b.t === t)) bumps.push({ t, time: 0 }); };

  // ---------- 粒子与飘字 ----------
  function part(x, y, z, vx, vy, vz, life, geo, color, grav, spin, ribbon=false) {
    const m = new THREE.Mesh(geo, pmat(color)); m.position.set(x, y, z); scene.add(m);
    parts.push({ m, vx, vy, vz, life, max: life, grav, spin, ribbon });
  }
  W.debris = function (x, y) {
    const cols = [0xd86420, 0xb4480e, 0xe88038, 0x7a2c08];
    for (let i = 0; i < 10; i++) part(x + (Math.random() - 0.5) * 0.6, y + (Math.random() - 0.5) * 0.6, (Math.random() - 0.5) * 0.6, (Math.random() - 0.5) * 7, 5 + Math.random() * 8, (Math.random() - 0.5) * 4, 1.2, PG.box, cols[i % 4], 30, 9);
  };
  W.spark = function (x, y, color, n, sp) {
    for (let i = 0; i < n; i++) { const a = Math.random() * Math.PI * 2, s = (sp || 3) * (0.5 + Math.random()); part(x, y, 0.6, Math.cos(a) * s, Math.sin(a) * s + 1, Math.random() * 2, 0.45, PG.sph, color, 6, 0); }
  };
  W.dust = function (x, y) { for (let i = 0; i < 4; i++) part(x + (Math.random() - 0.5) * 0.4, y + 0.05, 0.55, (Math.random() - 0.5) * 2, 0.6 + Math.random(), 0, 0.32, PG.sph, 0xffffff, 0, 0); };
  W.ribbons=function(x,y){
    const colors=[0xffd344,0x4cffff,0xff6a80,0x9cff75];
    for(let i=0;i<20;i++){
      const side=i%2?-1:1;
      part(x+side*0.8,y,0.6,side*(1.5+Math.random()*4),3+Math.random()*4,0.5,
        1.15,PG.box,colors[i%4],13,side*9,true);
    }
  };
  W.firework = function (x, y) {
    const cols = [0xff4a4a, 0xffd23a, 0x4ad0ff, 0x7dff6a, 0xff7ae0, 0xffffff], col = cols[(Math.random() * cols.length) | 0];
    for (let i = 0; i < 28; i++) { const a = Math.random() * Math.PI * 2, b = (Math.random() - 0.5) * 1.2, s = 5 + Math.random() * 4; part(x, y, -1, Math.cos(a) * Math.cos(b) * s, Math.sin(a) * Math.cos(b) * s, Math.sin(b) * s, 0.9, PG.sph, col, 5, 0); }
    SM.audio.sfx.firework();
  };
  W.popup = function (x, y, text, color) {
    const s = new THREE.Sprite(new THREE.SpriteMaterial({ map: T.text(text, color), depthTest: false, transparent: true }));
    s.scale.set(1.7, 0.64, 1); s.position.set(x, y, 0.9); scene.add(s); pops.push({ s, life: 0.9 });
  };

  let time = 0;
  W.update = function (dt, focusX, focusY) {
    time += dt; W.time=time; W.environment(time);
    T.mat.question.emissiveIntensity = 0.1 + 0.09 * Math.sin(time * 5);
    for (let i = bumps.length - 1; i >= 0; i--) {
      const b = bumps[i]; b.time += dt;
      if (b.time >= 0.18 || !b.t.mesh) { if (b.t.mesh) b.t.mesh.position.y = b.t.by; bumps.splice(i, 1); continue; }
      b.t.mesh.position.y = b.t.by + Math.sin((b.time / 0.18) * Math.PI) * 0.3;
    }
    for (let i = parts.length - 1; i >= 0; i--) {
      const p = parts[i]; p.life -= dt;
      if (p.life <= 0) { scene.remove(p.m); parts.splice(i, 1); continue; }
      p.vy -= p.grav * dt; const m = p.m;
      m.position.x += p.vx * dt; m.position.y += p.vy * dt; m.position.z += p.vz * dt;
      if (p.spin) { m.rotation.x += p.spin * dt; m.rotation.z += p.spin * 0.7 * dt; }
      const size=Math.max(0.01,Math.min(1,p.life/p.max*1.6));
      if(p.ribbon)m.scale.set(size*0.36,size*1.2,size*0.1);
      else m.scale.setScalar(size);
    }
    for (let i = pops.length - 1; i >= 0; i--) {
      const p = pops[i]; p.life -= dt; p.s.position.y += dt * 1.3; p.s.material.opacity = Math.min(1, p.life * 2.5);
      if (p.life <= 0) { scene.remove(p.s); p.s.material.dispose(); pops.splice(i, 1); }
    }
    if (focusX !== undefined) {
      sun.position.set(focusX + 9, 24, 16); sun.target.position.set(focusX, 4, -5); sun.target.updateMatrixWorld();
      playerLight.position.set(SM.E.p.x, focusY + 1, 2.5);
    }
  };
  W.render = function () { renderer.render(scene, camera); };
})();
