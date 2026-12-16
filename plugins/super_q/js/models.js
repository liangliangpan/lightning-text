// 角色与道具模型：全部用基础几何体拼装
(function () {
  const SM = (window.SM = window.SM || {});
  const M = (SM.M = {});
  const std = (c, o) => new THREE.MeshStandardMaterial(Object.assign({ color: c, roughness: 0.6, metalness: 0 }, o || {}));
  const G = {
    sphere: new THREE.SphereGeometry(1, 28, 18),
    hemi: new THREE.SphereGeometry(1, 28, 12, 0, Math.PI * 2, 0, Math.PI / 2),
    cyl: new THREE.CylinderGeometry(1, 1, 1, 36),
    box: new THREE.BoxGeometry(1, 1, 1),
    cone: new THREE.ConeGeometry(1, 1, 20),
    torus: new THREE.TorusGeometry(1, 0.13, 12, 40),
    capsule: (r, l) => new THREE.CapsuleGeometry(r, l, 6, 16),
  };
  M.G = G;
  function add(parent, geo, mat, x, y, z, sx, sy, sz) {
    const m = new THREE.Mesh(geo, mat);
    m.position.set(x || 0, y || 0, z || 0);
    if (sx !== undefined) m.scale.set(sx, sy === undefined ? sx : sy, sz === undefined ? sx : sz);
    m.castShadow = true; parent.add(m); return m;
  }
  M.add = add;

  // ---------- 主角（默认面朝 +Z） ----------
  M.player = function () {
    const g = new THREE.Group(), b = new THREE.Group(); g.add(b);
    const mats = {
      hat:std(0xfa7327), suit:std(0x136b7e), shoe:std(0x19253a), white:std(0xfff7d7),
      lens:std(0x072339,{roughness:0.22}), glow:std(0x81ffff,{emissive:0x34d9fa,emissiveIntensity:0.7}),
      gold:std(0xffcb43,{metalness:0.3}), scarf:std(0xff493e)
    };
    // A little boiler mechanic with a brass diving helmet, lit goggles and a scarf.
    add(b,G.capsule(0.215,0.115),mats.suit,0,0.43,0);
    add(b,G.sphere,mats.white,0,0.43,0.116,0.159,0.16,0.12);
    add(b,G.sphere,mats.gold,0,0.43,0.222,0.076,0.076,0.04);
    add(b,G.cyl,mats.scarf,0,0.64,0,0.25,0.1,0.25);
    add(b,G.box,mats.scarf,0,0.60,-0.36,0.16,0.076,0.44).rotation.x=-0.22;
    add(b,G.capsule(0.094,0.19),mats.gold,0,0.45,-0.21);
    const h=new THREE.Group(); h.position.y=0.86; b.add(h);
    add(h,G.sphere,mats.hat,0,0,0,0.33,0.29,0.30);
    add(h,G.sphere,mats.gold,0,-0.01,0.11,0.328,0.236,0.235);
    add(h,G.sphere,mats.lens,0,-0.01,0.135,0.315,0.212,0.228);
    add(h,G.cyl,mats.suit,0,0.265,0,0.11,0.09,0.11);
    add(h,G.sphere,mats.glow,0,0.31,0,0.078);
    for(const s of [-1,1]) {
      add(h,G.sphere,mats.glow,0.117*s,0.008,0.346,0.038,0.083,0.022);
      add(h,G.sphere,mats.suit,s*0.31,-0.03,-0.015,0.059,0.123,0.124);
      add(h,G.sphere,mats.gold,s*0.35,-0.03,-0.015,0.027,0.081,0.082);
    }
    const arms = [], legs = [];
    for (const s of [-1, 1]) {
      const a = new THREE.Group(); a.position.set(s * 0.265, 0.58, 0); b.add(a);
      add(a, G.capsule(0.065, 0.14), mats.hat, 0, -0.1, 0); add(a, G.sphere, mats.white, 0, -0.25, 0, 0.092);
      a.rotation.z = s * 0.18; arms.push(a);
      const l = new THREE.Group(); l.position.set(s * 0.105, 0.3, 0); b.add(l);
      add(l, G.capsule(0.08, 0.1), mats.suit, 0, -0.1, 0); add(l, G.sphere, mats.shoe, 0, -0.235, 0.045, 0.1, 0.066, 0.15);
      legs.push(l);
    }
    g.userData = { body: b, head: h, arms, legs, mats, all: Object.values(mats) };
    return g;
  };

  // Clockwork critters share limbs but have distinct silhouettes and motion.
  M.drone = function(kind, rank=0) {
    const g=new THREE.Group(), b=new THREE.Group(); g.add(b);
    const palette=[0xff743d,0x61bfdb,0x93cf60,0xffb742,0xca7dff,0x6cead9,0xff85ac,0xff4339];
    const color={shield:0x3557be,drum:0x13afb4,seeker:0xde69cf,tosser:0x3389c7,sprout:0xfd482c,hopper:0xef5c36,fly:0x7460ef,jelly:0xff5286,ray:0x32afcc,
                 shell:0x50bb7c,walker:0xb46431,guard:palette[rank]};
    const main=std(color[kind]), ink=std(0x21213b), brass=std(0xffbe49), white=std(0xfff5d4),
      glow=std(0x82fffa,{emissive:0x21bfd9,emissiveIntensity:0.85});
    const soft=new THREE.Group(),feet=[],fins=[];
    b.add(soft);
    add(b,G.sphere,main,0,0.415,0,0.465,0.365,0.4);
    add(soft,G.sphere,ink,0,0.44,0.236,0.407,0.21,0.198);
    for(const s of [-1,1]){
      add(soft,G.sphere,kind==='guard'?glow:white,0.15*s,0.46,0.42,0.06,0.093,0.03);
      if (['walker','shield','shell','hopper','guard','tosser'].includes(kind))
        feet.push(add(soft,G.sphere,ink,s*0.208,0.08,0.04,0.16,0.091,0.2));
      if (kind==='ray'||kind==='fly'||kind==='seeker')
        fins.push(add(b,G.sphere,kind==='ray'?main:white,s*0.435,0.52,0,0.28,0.07,0.18));
      if (kind==='hopper'||kind==='guard')
        add(b,G.cone,brass,s*0.27,0.76,0,0.09,0.32,0.09).rotation.z=-s*0.55;
      if (kind==='jelly') {
        add(b,G.cone,white,s*0.22,0.81,0,0.092,0.27,0.1);
        fins.push(add(b,G.cyl,main,s*0.22,0.1,0,0.057,0.41,0.057));
      }
    }
    if(kind==='shield'){
      add(b,G.box,brass,0,0.4,0.46,0.66,0.78,0.14);
      add(b,G.box,main,0,0.4,0.55,0.54,0.64,0.07);
      add(b,G.box,glow,0,0.4,0.6,0.24,0.24,0.05).rotation.z=0.785;
    }
    if(kind==='drum'){
      add(b,G.cyl,brass,0,0.75,0,0.78,0.12,0.46);
      add(b,G.cyl,glow,0,0.8,0,0.66,0.06,0.32);
    }
    if(kind==='sprout'){
      for(let j=-1;j<=1;j++)add(b,G.cone,white,j*0.22,0.8,0,0.115,0.36,0.115).rotation.z=-j*0.36;
      add(b,G.cyl,std(0x2bb370),0,-0.23,0,0.106,0.85,0.106);
    }
    if(kind==='tosser'){
      add(b,G.box,brass,0,0.75,0,0.62,0.12,0.28);
      for(const d of [-1,1])add(b,G.sphere,ink,d*0.45,0.43,0,0.158);
    }
    if(kind==='seeker')add(b,G.torus,glow,0,0.66,0,0.45,0.45,0.23).rotation.x=1.57;
    if(kind==='guard'||kind==='shell') {
      add(b,G.torus,brass,0,0.24,0,0.446,0.418,0.55).rotation.x=Math.PI/2;
      if(kind==='guard') {
        for(const s of [-1,1]) add(b,G.sphere,ink,s*0.51,0.35,0,0.16,0.19,0.16);
        add(b,G.cyl,glow,0,0.778,0,0.225,0.104,0.225);
        // Readable crests even when the core flashes to signal an attack.
        for(const side of [-1,1]){
          if(rank===1||rank===4)add(b,G.torus,brass,side*0.5,0.4,0.04,0.18).rotation.y=side*0.55;
          if(rank===2||rank===5)add(b,G.box,white,side*0.49,0.62,0,0.19,0.4,0.28).rotation.z=-side*0.6;
          if(rank===3||rank===6)add(b,G.cone,glow,side*0.52,0.34,0.13,0.12,0.42,0.12).rotation.z=side*1.3;
        }
        if(rank>=4)add(b,G.torus,rank===7?glow:brass,0,0.43,-0.38,0.63).rotation.z=0.65;
        if(rank===7)for(let i=-2;i<=2;i++){
          const a=i*0.65;
          add(b,G.cone,brass,Math.sin(a)*0.75,0.43+Math.cos(a)*0.75,-0.39,0.093,0.31,0.08).rotation.z=-a;
        }
        g.scale.setScalar(2.23);
      }
    } else if(kind==='walker') add(b,G.cyl,brass,0,0.75,0,0.15,0.1,0.15);
    if(kind==='ray') add(b,G.cone,brass,0,0.38,-0.42,0.22,0.42,0.1).rotation.x=Math.PI/2;
    g.userData={body:b,soft,feet,fins,glow,main};
    return g;
  };
  M.goomba=()=>M.drone('walker');
  M.koopa=()=>M.drone('shell');

  // ---------- 道具 ----------
  M.coin = function () {
    const g = new THREE.Group();
    const gold = std(0xffc21a, { metalness: 0.55, roughness: 0.26, emissive: 0x7a4a00, emissiveIntensity: 0.35 });
    add(g, G.cyl, gold, 0, 0, 0, 0.3, 0.07, 0.3).rotation.x = Math.PI / 2;
    add(g, G.torus, gold, 0, 0, 0, 0.27, 0.27, 0.5);
    add(g, G.box, std(0xffe680, { metalness: 0.5, roughness: 0.3, emissive: 0x7a4a00, emissiveIntensity: 0.4 }), 0, 0, 0, 0.09, 0.26, 0.11);
    return g;
  };
  M.mushroom = function (capColor) {
    const g = new THREE.Group();
    const red = std(capColor || 0xe8232b, { roughness: 0.4 }), white = std(0xffffff), stem = std(0xffe8c0), black = std(0x101010);
    add(g, G.hemi, red, 0, 0.3, 0, 0.4, 0.34, 0.4); add(g, G.cyl, red, 0, 0.25, 0, 0.4, 0.1, 0.4);
    add(g, G.cyl, stem, 0, 0.14, 0, 0.2, 0.28, 0.2);
    add(g, G.sphere, white, 0, 0.5, 0.2, 0.11, 0.11, 0.07); add(g, G.sphere, white, 0.27, 0.4, 0.1, 0.09, 0.09, 0.06);
    add(g, G.sphere, white, -0.27, 0.4, 0.1, 0.09, 0.09, 0.06); add(g, G.sphere, white, 0, 0.62, 0, 0.1, 0.05, 0.1);
    for (const s of [-1, 1]) add(g, G.sphere, black, s * 0.07, 0.16, 0.195, 0.03, 0.06, 0.02);
    return g;
  };
  M.flower = function () {
    const g = new THREE.Group();
    const green = std(0x2fae3c), red = std(0xff4a1a, { emissive: 0xff3a00, emissiveIntensity: 0.5 }), yel = std(0xffe14a, { emissive: 0xffa000, emissiveIntensity: 0.45 }), black = std(0x101010);
    add(g, G.cyl, green, 0, 0.17, 0, 0.035, 0.34, 0.035);
    add(g, G.sphere, green, 0.1, 0.1, 0, 0.1, 0.04, 0.06); add(g, G.sphere, green, -0.1, 0.17, 0, 0.1, 0.04, 0.06);
    const head = new THREE.Group(); head.position.y = 0.5; g.add(head);
    add(head, G.torus, red, 0, 0, 0, 0.17, 0.17, 0.9);
    add(head, G.sphere, yel, 0, 0, 0.03, 0.145, 0.145, 0.085);
    for (const s of [-1, 1]) add(head, G.sphere, black, s * 0.05, 0.01, 0.11, 0.022, 0.05, 0.015);
    g.userData = { head };
    return g;
  };
  function starShape(R, r, n) {
    const s = new THREE.Shape();
    for (let i = 0; i < n * 2; i++) { const a = (i * Math.PI) / n + Math.PI / 2, rad = i % 2 ? r : R; i ? s.lineTo(Math.cos(a) * rad, Math.sin(a) * rad) : s.moveTo(Math.cos(a) * rad, Math.sin(a) * rad); }
    s.closePath(); return s;
  }
  M.star = function () {
    const g = new THREE.Group();
    const geo = new THREE.ExtrudeGeometry(starShape(0.38, 0.17, 5), { depth: 0.1, bevelEnabled: true, bevelThickness: 0.045, bevelSize: 0.045, bevelSegments: 3 });
    geo.center();
    add(g, geo, std(0xffd81a, { metalness: 0.4, roughness: 0.3, emissive: 0xffb000, emissiveIntensity: 0.6 }));
    const black = std(0x101010);
    for (const z of [-0.105, 0.105]) for (const s of [-1, 1]) add(g, G.sphere, black, s * 0.06, 0.03, z, 0.025, 0.06, 0.02);
    return g;
  };
  M.fireball = function () {
    const g = new THREE.Group();
    add(g, G.sphere, std(0xff7a1a, { emissive: 0xff4a00, emissiveIntensity: 1.2, roughness: 0.4 }), 0, 0, 0, 0.16);
    add(g, G.sphere, std(0xffe27a, { emissive: 0xffc000, emissiveIntensity: 1.4 }), 0, 0, 0.06, 0.09);
    return g;
  };

  // ---------- 场景物件 ----------
  M.shard=function(echo){
    const g=new THREE.Group(),gold=std(0xffc132,{emissive:0xff8610,emissiveIntensity:0.55});
    const white=new THREE.MeshBasicMaterial({color:0xfff7b3});
    if(echo){
      const pale=new THREE.MeshBasicMaterial({color:0xffeda5,transparent:true,opacity:0.56,depthWrite:false});
      add(g,G.torus,pale,0,0,0,0.44);
      add(g,G.box,pale,0,0,0,0.24,0.24,0.12).rotation.z=Math.PI/4;
      return g;
    }
    add(g,G.torus,std(0x974100),0,0,-0.08,0.47);
    add(g,G.torus,gold,0,0,0,0.44);
    for(let i=0;i<4;i++){
      const a=Math.PI/2*i;
      add(g,G.cone,white,0.23*Math.sin(a),0.23*Math.cos(a),0.05,0.17,0.46,0.15).rotation.z=-a;
    }
    add(g,G.box,gold,0,0,0.12,0.24,0.24,0.18).rotation.z=Math.PI/4;
    return g;
  };
  M.pipe = function (h) {
    const g = new THREE.Group(), side = SM.T.mat.pipeSide, top = SM.T.mat.pipeTop, lh = 0.5;
    const body = new THREE.Mesh(new THREE.CylinderGeometry(0.9, 0.9, h - lh, 48, 1, true), side);
    body.position.y = (h - lh) / 2; body.castShadow = body.receiveShadow = true; g.add(body);
    const lip = new THREE.Mesh(new THREE.CylinderGeometry(1.0, 1.0, lh, 48), [side, top, top]);
    lip.position.y = h - lh / 2; lip.castShadow = lip.receiveShadow = true; g.add(lip);
    return g;
  };
  M.flagpole = function (h) {
    const g = new THREE.Group();
    add(g, G.cyl, std(0xdff5d8, { metalness: 0.35, roughness: 0.3 }), 0, h / 2, 0, 0.055, h, 0.055);
    add(g, G.sphere, std(0xffd23a, { metalness: 0.5, roughness: 0.3 }), 0, h + 0.12, 0, 0.15);
    const flag = new THREE.Mesh(new THREE.PlaneGeometry(1.3, 1.0), SM.T.mat.flag);
    flag.position.set(-0.72, h - 0.6, 0); flag.castShadow = true; g.add(flag);
    g.userData = { flag, h };
    return g;
  };
  M.castle = function () {
    const g = new THREE.Group(), mat = SM.T.mat.castle, dark = std(0x160c06, { roughness: 1 });
    const cells = [];
    for (let x = 0; x < 5; x++) for (let y = 0; y < 4; y++) cells.push([x, y]);
    for (let x = 1; x <= 3; x++) for (let y = 4; y <= 5; y++) cells.push([x, y]);
    cells.push([0, 4], [4, 4], [1, 6], [3, 6]);
    const im = new THREE.InstancedMesh(new THREE.BoxGeometry(1, 1, 2.2), mat, cells.length), m4 = new THREE.Matrix4();
    cells.forEach((c, i) => { m4.makeTranslation(c[0] + 0.5, c[1] + 0.5, -0.6); im.setMatrixAt(i, m4); });
    im.castShadow = im.receiveShadow = true; g.add(im);
    add(g, G.box, dark, 2.5, 0.8, 0.51, 1.2, 1.6, 0.04);
    add(g, G.cyl, dark, 2.5, 1.6, 0.51, 0.6, 0.04, 0.6).rotation.x = Math.PI / 2;
    for (const w of [[1.5, 2.6], [3.5, 2.6], [2.5, 4.9]]) add(g, G.box, dark, w[0], w[1], 0.51, 0.5, 0.7, 0.04);
    return g;
  };
  M.cloud = function () {
    const g = new THREE.Group(), m = std(0xffffff, { roughness: 1, emissive: 0xffffff, emissiveIntensity: 0.18 });
    for (const p of [[0, 0, 0, 1], [1.1, -0.12, 0.1, 0.75], [-1.1, -0.16, -0.1, 0.7], [0.5, 0.45, -0.1, 0.7], [-0.5, 0.4, 0.1, 0.65]]) {
      const s = new THREE.Mesh(G.sphere, m); s.position.set(p[0], p[1], p[2]); s.scale.set(p[3], p[3] * 0.72, p[3] * 0.8); g.add(s);
    }
    return g;
  };
  M.hill = function (w, h, color) {
    const g = new THREE.Group(), m = std(color || 0x2f9e48, { roughness: 0.95 }), d = std(0x1f7a36, { roughness: 0.95 });
    add(g, G.sphere, m, 0, 0, 0, w, h, w * 0.55);
    for (const p of [[-0.35, 0.45], [0.25, 0.6], [0.05, 0.28], [0.45, 0.32]]) {
      const y = p[1] * h, x = p[0] * w, z = w * 0.55 * Math.sqrt(Math.max(0.05, 1 - (x / w) ** 2 - (y / h) ** 2));
      add(g, G.sphere, d, x, y, z, w * 0.07, h * 0.1, 0.08);
    }
    return g;
  };
  M.bush = function () {
    const g = new THREE.Group(), m = std(0x45b858, { roughness: 0.9 });
    for (const p of [[0, 0.35, 0, 0.55], [0.6, 0.28, 0, 0.42], [-0.6, 0.28, 0, 0.42], [0.25, 0.6, 0, 0.38]]) add(g, G.sphere, m, p[0], p[1], p[2], p[3], p[3] * 0.85, p[3] * 0.7);
    return g;
  };
  M.platform = function (w,mode) {
    const g = new THREE.Group(), m = std(({cart:0x24d5c9,chain:0xf45735,fall:0xfb6027,spring:0x29e2bc,slide:0xecc567,lift:0xa290ff})[mode]||0xf2c14e, { roughness: 0.5, metalness: 0.1 }), d = std(0xb8791a, { roughness: 0.6 });
    add(g, G.box, m, 0, -0.12, 0, w, 0.24, 1);
    if(mode==='cart'){
      add(g,G.box,d,0,-0.38,0,w-0.32,0.44,0.85);
      for(const side of [-1,1]){
        add(g,G.cyl,std(0x233753),side*1.25,-0.62,0,0.32,1,0.32).rotation.x=1.57;
        add(g,G.torus,m,side*1.25,-0.62,0.51,0.18);
      }
    }
    if(mode==='spring') {
      for (const s of [-1,1]) add(g,G.box,std(0xffffff),s*0.2,-0.12,0.51,0.46,0.065,0.04).rotation.z=-s*0.37;
      for(let i=0;i<3;i++)add(g,G.cyl,d,0,-0.26-i*0.06,0,0.46,0.035,0.46);
    } else for (let i = 0; i < w; i++) add(g, G.sphere, d, -w / 2 + 0.5 + i, -0.12, 0.5, 0.09);
    return g;
  };
})();
