// 玩家、敌人、道具、火球、移动平台
(function () {
  const SM = (window.SM = window.SM || {}), W = SM.W, M = SM.M, A = SM.audio;
  const E = (SM.E = {});
  const enemies = [], items = [], balls = [], plats = [];
  const GRAV_UP = 32, GRAV_DOWN = 47, JUMP_V = 16.85, WALK = 5.3, RUN = 7.9;
  const tmpC = new THREE.Color();
  let p;

  E.init = function () {
    p = E.p = { mesh: M.player(), x: 0, y: 0, vx: 0, vy: 0, w: 0.62, h: 0.9, dir: 1, onGround: false, power: 0, invuln: 0, star: 0, starOn: false,
      state: 'play', animT: 0, walkAmp: 0, squash: 0, fireCd: 0, jumpBuf: 0, coyote: 0, combo: 0, phase: 0, t: 0, done: false };
    W.scene.add(p.mesh); E.setPower(0);
  };
  E.setPower = function (n) {
    p.power=n;
    p.duck=!!n && (p.duck || !W.canStand(p));
    p.h=n&&!p.duck?1.62:0.9;
    const m = p.mesh.userData.mats;
    if (n === 2) { m.hat.color.set(0xffffff); m.suit.color.set(0xfa7327); } else { m.hat.color.set(0xfa7327); m.suit.color.set(0x136b7e); }
  };
  function setStar(on) {
    if (on === p.starOn) return; p.starOn = on;
    if (!on) for (const m of p.mesh.userData.all) { m.emissive.set(0x000000); m.emissiveIntensity = 0; }
  }
  E.resetPlayer = function (x, y) {
    p.x = x; p.y = y; p.vx = p.vy = 0; p.dir = 1; p.onGround = false; p.state = 'play'; p.invuln = 0; p.star = 0;
    p.squash = 0; p.phase = 0; p.t = 0; p.done = false; p.combo = 0; p.jumpBuf = 0; p.coyote = 0;
    Object.assign(p,{unlockedGate:false, swim:0, duck:false, climb:null, entering:0, cut:false, skid:false, sprint:0, fireCd:0, transit:null, portalLock:false, boost:0, riding:null, groundY:y, wasY:y});
    p.h=p.power?1.62:0.9;
    p.mesh.position.set(x,y,0);
    p.mesh.userData.body.scale.setScalar(p.h/1.1);
    p.mesh.visible = true; p.mesh.rotation.set(0, 0.8, 0); setStar(false);
  };
  E.loadLevel = function (L) {
    for (const list of [enemies, items, balls, plats]) { for (const o of list) W.release(o.mesh); list.length = 0; }
    for (const d of L.enemies) spawnEnemy(d);
    for (const d of L.items){
      if(d.kind==='shard'&&(SM.G.runMask&(1<<d.slot)))continue;
      E.spawnItem(d);
    }
    for (const d of L.plats) {
      const mesh = M.platform(d.w,d.mode); W.scene.add(mesh); mesh.position.set(d.x+d.w/2,d.y,0);
      if(d.mode==='wheel')mesh.position.x+=d.range;
      plats.push({...d,x:d.x+(d.mode==='wheel'?d.range:0), x0:d.x, y0:d.y, dx:0, dy:0, t:0, drop:0, trip:0, mesh});
    }
    E.resetPlayer(L.startX, L.G);
    E.clock=0; E.boss=null; E.bolts=[];
  };
  E.lists = { enemies, items, balls, plats };
  E.spawnEnemy = spawnEnemy;
  E.clearStar = function () { setStar(false); };

  function spawnEnemy(d) {
    const k = d.kind, mesh = k === 'koopa' ? M.koopa() : k === 'goomba' ? M.goomba() : M.drone(k);
    W.scene.add(mesh);
    const e = { kind: k, home:d.x, base:d.y, range:d.range || 2, x: d.x, y: d.y, vx: 0, vy: 0, w: 0.72, h: 0.8, dir: -1, state: 'walk', t: 0, active: false, mesh, speed: k === 'koopa' ? 1.0 : 1.25, anim: Math.random() * 6 };
    if(k==='drum')e.w=1.56;
    if(k==='tosser'){
      e.orb=M.fireball(); e.orb.visible=false;
      e.aim=0; e.spent=false; W.lg.add(e.orb);
    }
    if(k==='sprout')mesh.visible=false;
    mesh.position.set(e.x, e.y, 0); enemies.push(e);
    return e;
  }
  E.spawnItem = function (d) {
    const k = d.kind === 'power' ? (p.power === 0 ? 'mushroom' : 'flower') : d.kind;
    const mesh = k==='shard'?M.shard(SM.G.shards[SM.G.level]&(1<<d.slot)):k === 'coin' || k === 'popcoin' ? M.coin() : k === 'mushroom' ? M.mushroom(0xe8232b) : k === '1up' ? M.mushroom(0x2fae3c) : k === 'flower' ? M.flower() : M.star();
    W.scene.add(mesh);
    const isCoin = k==='shard' || k === 'coin' || k === 'popcoin';
    const it = { kind: k, slot:d.slot, x: d.x, y: isCoin ? d.y + 0.2 : d.y, vx: d.starter ? 3.6 : k === 'star' ? 2.4 : 1.5, vy: k === 'popcoin' ? 11 : 0, w: isCoin ? 0.5 : 0.7, h: isCoin ? 0.6 : 0.7,
      state: isCoin || d.ready ? 'move' : 'emerge', t: 0, y1: d.y + 1, mesh };
    mesh.position.set(it.x, isCoin ? it.y + 0.3 : it.y, 0);
    items.push(it);
    return it;
  };

  function killEnemy(e, score) {
    if (e.state === 'dead') return;
    e.state = 'dead'; e.t = 0; e.vy = 11; SM.G.addScore(score); W.popup(e.x, e.y + 1.1, String(score));
  }
  function hurt() {
    if (p.invuln > 0 || p.star > 0 || p.state !== 'play') return;
    if (p.power > 0) { E.setPower(p.power - 1); p.invuln = 2.2; A.sfx.powerdown(); } else E.die();
  }
  E.die = function () {
    if (p.state !== 'play') return;
    p.state = 'dead'; p.vy = 15; p.vx = 0; p.t = 0; A.stopMusic(); A.sfx.die(); SM.G.onDead();
  };
  E.bumpAbove = function (c, ty) {
    for (const e of enemies) {
      if (!e.mesh.visible || e.state === 'dead' || e.state === 'squash') continue;
      if (Math.abs(e.x - (c + 0.5)) < 0.8 && Math.abs(e.y - (ty + 1)) < 0.2) { A.sfx.kick(); killEnemy(e, 100); }
    }
    for (const it of items) if (it.state === 'move' && it.kind !== 'coin' && it.kind!=='shard' && Math.abs(it.x - (c + 0.5)) < 0.8 && Math.abs(it.y - (ty + 1)) < 0.2) it.vy = 8;
  };

  function collect(it) {
    const G = SM.G;
    if(it.kind==='shard')G.takeShard(it);
    else if (it.kind === 'coin') { G.addCoin(); G.addScore(200); A.sfx.coin(); W.spark(it.x, it.y + 0.3, 0xffe27a, 6, 3); }
    else if (it.kind === 'mushroom') { if (p.power === 0) E.setPower(1); G.addScore(1000); A.sfx.powerup(); W.popup(it.x, it.y + 1.1, '1000'); }
    else if (it.kind === '1up') { G.addLife(); A.sfx.oneup(); W.popup(it.x, it.y + 1.1, '1UP', '#7dff6a'); }
    else if (it.kind === 'flower') { E.setPower(2); G.addScore(1000); A.sfx.powerup(); W.popup(it.x, it.y + 1.1, '1000'); }
    else if (it.kind === 'star') { p.star = 11; G.addScore(1000); A.sfx.powerup(); A.music('star'); W.popup(it.x, it.y + 1.1, '1000'); }
  }

  function updateItem(it, dt) {
    it.t += dt;
    if(it.kind==='shard'){
      it.mesh.rotation.y=Math.sin(it.t*2)*0.58;
      it.mesh.position.y=it.y+0.3+Math.sin(it.t*3)*0.065;return true;
    }
    if (it.kind === 'coin') { it.mesh.rotation.y += dt * 4; return true; }
    if (it.kind === 'popcoin') { it.vy -= 30 * dt; it.y += it.vy * dt; it.mesh.position.y = it.y + 0.3; it.mesh.rotation.y += dt * 16; return it.t < 0.5; }
    if (it.state === 'emerge') {
      it.y += dt / 0.6;
      if (it.y >= it.y1) { it.y = it.y1; it.state = 'move'; }
      it.mesh.position.y = it.y; return true;
    }
    if (it.kind === 'flower') { it.mesh.userData.head.scale.setScalar(1 + Math.sin(it.t * 8) * 0.08); return true; }
    it.vy -= 36 * dt; if (it.vy < -18) it.vy = -18;
    if (W.moveX(it, it.vx * dt)) it.vx = -it.vx;
    if (W.moveY(it, it.vy * dt)) { if (it.vy < 0 && it.kind === 'star') it.vy = 11; else if (it.vy < 0) it.vy = 0; }
    if (it.y < -5) return false;
    it.mesh.position.set(it.x, it.y, 0);
    if (it.kind === 'star') it.mesh.rotation.y += dt * 5;
    return true;
  }

  function openGate(o,dt){
    const {lock,G}=W.level;
    if(!lock||p.unlockedGate||o.y>=G+3||o.y+o.h<=G)return false;
    if(Math.abs(o.x+o.vx*dt-lock-0.5)>0.51+o.w/2)return false;
    p.unlockedGate=true;
    W.spark(lock+0.5,G+1.4,0x59ffe2,18,4);A.sfx.bell();
    return true;
  }

  function rebound(e){
    if(!p.holding)return 11.5;
    if(e.kind!=='drum'||Math.abs(p.vx)<4.9)return 16.5;
    const dir=Math.sign(p.vx);
    const next=enemies.find(o=>o.kind==='drum'&&o.state==='walk'&&(o.x-e.x)*dir>0&&Math.abs(o.x-e.x)<6);
    if(!next)return 16.5;
    // Vary the rebound height, never move the player sideways. Two gravity values
    // give time of flight v * (1/gUp + 1/sqrt(gUp*gDown)) at equal heights.
    const flight=(next.x-p.x)/(dir*Math.max(WALK,Math.abs(p.vx)));
    return THREE.MathUtils.clamp((flight+0.005)/(1/GRAV_UP+1/Math.sqrt(GRAV_UP*GRAV_DOWN)),10,19.3);
  }

  function updateEnemy(e, dt) {
    if(e.orb)e.orb.visible=false;
    if (e.state === 'dead') { e.t += dt; e.vy -= 36 * dt; e.y += e.vy * dt; e.mesh.position.y = e.y; e.mesh.rotation.x += dt * 9; return e.y > -6; }
    if (e.state === 'squash') { e.t += dt; e.mesh.userData.body.scale.y = 0.22; return e.t < 0.45; }
    if (E.inRoom() || E.boss?.hp || (Math.abs(e.x-p.x)>20 && e.state!=='shellMove')) return true;
    if (!e.active) { if (e.x < p.x + 12) e.active = true; else return true; }
    e.t += dt;
    const air = ['ray','jelly','fly'].includes(e.kind);
    if(e.kind==='drum'){
      e.dir=0;
    }else if(e.kind==='sprout'){
      // Don't emerge under a player already standing on the rim.
      if(!e.mesh.visible&&Math.abs(p.x-e.x)<1.4)e.t=0;
      const phase=e.t%3.7;
      e.mesh.visible=phase>=0.68&&phase<2.72;
      if(!e.mesh.visible)return true;
      e.y=e.base-0.78+1.35*Math.min(1,(phase-0.68)*3,(2.72-phase)*3);
      e.dir=Math.sign(p.x-e.x);
    }else if(e.kind==='tosser'){
      const phase=e.t%3.35;
      e.dir=Math.sign(p.x-e.x);
      e.mesh.userData.main.emissive.set(phase>=0.45&&phase<1.15?0xf75d15:0);
      if(phase<1.15){
        e.aim=THREE.MathUtils.clamp(p.x-e.x,-8,8);e.spent=false;
        if(phase>=0.45){e.orb.visible=true;e.orb.position.set(e.x,1+e.y,0);}
      }else if(!e.spent){
        const t=phase-1.15;
        const orb={x:e.x+e.aim*t,y:e.y+0.8+t*(7.5-8.3*t),w:0.32,h:0.32};
        e.orb.position.set(orb.x,orb.y+0.16,0);e.orb.visible=true;
        if(W.overlap(p,orb)){hurt();e.spent=true;}
        if(t>=1.6||W.tileAt(Math.floor(orb.x),Math.floor(orb.y)))e.spent=true;
        if(e.spent)e.orb.visible=false;
      }
    }else if(e.kind==='seeker'){
      const dx=THREE.MathUtils.clamp(p.x-e.home,-e.range,e.range)+e.home-e.x;
      const dy=THREE.MathUtils.clamp(p.y+0.26,e.base-1.6,e.base+1.4)-e.y;
      W.moveX(e,THREE.MathUtils.clamp(dx,-2.25*dt,2.25*dt));
      W.moveY(e,THREE.MathUtils.clamp(dy,-1.6*dt,1.6*dt));
      e.dir=Math.sign(p.x-e.x);
    }else if (air) {
      const jelly = e.kind==='jelly';
      e.x = e.home + (jelly ? 0 : Math.sin(e.t*1.45)*e.range);
      e.y = e.base + Math.sin(e.t*(jelly ? 1.65 : 2.35)) * (jelly ? e.range : 0.72);
      e.dir = Math.cos(e.t*1.45)<0 ? -1 : 1;
    } else {
    if (e.kind==='hopper' && e.vy===0 && e.t>1.6) { e.vy=12; e.t=0; }
    if(e.stun>0)e.stun-=dt;
    if (e.state==='walk' && !e.vy && !(e.stun>0) &&
        ((e.x-e.home)*e.dir>e.range+0.65 || !W.solidAt(Math.floor(e.x+e.dir*0.48),Math.floor(e.y-0.08)))) e.dir*=-1;
    e.vy = Math.max(-20,e.vy-40*dt);
    e.vx = e.state==='shell'||e.stun>0 ? 0 : e.dir * (e.state === 'shellMove' ? 10 : e.speed);
    if(e.state==='shellMove')openGate(e,dt);
    if (W.moveX(e, e.vx * dt)) { e.dir = -e.dir; if (e.state === 'shellMove') A.sfx.bump(); }
    if (W.moveY(e, e.vy * dt)) e.vy = 0;
    if (e.y < -5) return false;
    }
    e.anim += dt * (e.state === 'shellMove' ? 22 : 6);
    const ud = e.mesh.userData;
    if (e.kind === 'goomba') {
      ud.feet[0].position.z = 0.04 + Math.sin(e.anim) * 0.13; ud.feet[1].position.z = 0.04 - Math.sin(e.anim) * 0.13;
      ud.feet[0].position.y = 0.08 + Math.max(0, Math.cos(e.anim)) * 0.07; ud.feet[1].position.y = 0.08 + Math.max(0, -Math.cos(e.anim)) * 0.07;
      ud.body.rotation.z = Math.sin(e.anim) * 0.07; e.mesh.rotation.y = e.dir * 0.75;
    } else if (e.kind!=='koopa') {
      e.mesh.rotation.y = e.dir*(e.kind==='shield'?1.06:0.6);
      if(e.kind==='shield')ud.main.emissive.set(e.stun>0?0x794318:0);
      ud.body.scale.y = e.kind==='hopper' && e.t>1.3 ? 0.65 : 1 + Math.sin(e.anim)*0.07;
      ud.body.rotation.z=Math.sin(e.t*5)*0.1;
      for (const [i,fin] of ud.fins.entries()) fin.rotation.z=(i?1:-1)*Math.sin(e.t*14)*0.6;
    } else {
      ud.soft.visible = e.state === 'walk';
      e.mesh.rotation.y = e.state === 'shellMove' ? e.anim : e.dir * Math.PI / 2;
    }
    e.mesh.position.set(e.x, e.y, 0);
    if (e.state === 'shellMove') {
      for (const o of enemies) { if (o !== e && o.mesh.visible && o.state !== 'dead' && o.state !== 'squash' && W.overlap(e, o)) { e.chain=(e.chain||0)+1;
          A.sfx.kick(e.chain);killEnemy(o,500*Math.min(5,e.chain));
          if(e.chain===5){SM.G.addLife();A.sfx.oneup();W.popup(o.x,o.y+2,'1UP','#94ff74');} } }
    }
    if (p.state === 'play' && W.overlap(p, e)) {
      if (p.star > 0) { A.sfx.kick(); killEnemy(e, 200); }
      else if (e.state === 'shell') { e.state = 'shellMove'; e.dir = p.x < e.x ? 1 : -1; A.sfx.kick(); p.invuln = Math.max(p.invuln, 0.12); }
      else if (e.kind !== 'jelly' && e.kind !== 'sprout' && p.vy < 0 && p.wasY >= e.y + e.h - 0.24) {
        A.sfx.stomp(p.combo); p.vy=rebound(e);
        if(e.kind==='drum')W.spark(e.x,e.y+0.8,0x82ffea,9,4); p.onGround = false; p.coyote = 0; p.riding = null; p.boost=0.12;
        const sc=100*2**Math.min(p.combo,4); p.cut=false;p.combo++;
        if(p.combo===6){SM.G.addLife(); A.sfx.oneup();W.popup(e.x,e.y+1.2,'1UP','#94ff74');}
        else{SM.G.addScore(sc);W.popup(e.x,e.y+1.2,(p.combo>1?p.combo+SM.t('连踩  ','x  '):'')+sc);}
        if (e.kind === 'koopa') { e.state = 'shell'; e.chain=0; e.h = 0.55; } else { e.state = 'squash'; e.t = 0; }
      } else hurt();
    }
    return true;
  }

  function shoot() {
    const mesh = M.fireball(); W.scene.add(mesh);
    balls.push({ x: p.x + p.dir * 0.4, y: p.y + 0.55, vx: p.dir * 10.5, vy: 2, w: 0.3, h: 0.3, t: 0, mesh });
    A.sfx.fire();
  }
  function updateBall(b, dt) {
    b.t += dt; b.vy -= 34 * dt;
    let dead = false;
    if (openGate(b,dt)||W.moveX(b, b.vx * dt)) dead = true;
    else if (W.moveY(b, b.vy * dt)) { if (b.vy < 0) b.vy = 7.5; else dead = true; }
    if (b.y < -3 || b.t > 2.2) dead = true;
    if (!dead) for (const e of enemies) {
      if (!e.mesh.visible || e.state === 'dead' || e.state === 'squash') continue;
      if (W.overlap(b, e)) {
        if(e.kind==='shield'&&e.dir*b.vx<0){
          e.dir*=-1;e.stun=0.85;A.sfx.clang();W.spark(e.x,e.y+0.6,0x70eeff,8,3);
        }else{A.sfx.kick();killEnemy(e,200);}
        dead=true;break;
      }
    }
    if (!dead && E.boss && E.boss.hp>0 && W.overlap(b,E.boss)) { E.hitBoss(); dead=true; }
    if (dead) { W.spark(b.x, b.y + 0.15, 0xff9a2a, 6, 3); W.release(b.mesh); return false; }
    b.mesh.position.set(b.x, b.y + 0.15, 0.1); b.mesh.rotation.z -= dt * 14;
    return true;
  }

  function startClear() {
    const L = W.level, rel = Math.max(0, Math.min(1, (p.y - (L.G + 1)) / 6.5));
    const bonus = [100, 400, 800, 2000, 5000][Math.min(4, Math.floor(rel * 5))];
    p.state = 'clear'; p.phase = 0; p.vx = 0; p.vy = 0; p.clearFrom = p.y; p.dir = 1;
    p.x = L.flagX + 0.5 - 0.36; p.mesh.rotation.set(0, 0.8, 0);
    if (p.y < L.G + 0.9) { p.y=L.G+1; p.phase = 1; W.pole.userData.flag.position.y = 1.2; }
    W.ribbons(p.x,Math.max(L.G+2,p.y));
    A.stopMusic(); A.sfx.flag(); SM.G.addScore(bonus); W.popup(p.x + 0.9, p.y + 1, String(bonus)); SM.G.onClearStart();
  }
  function updateClear(dt) {
    const L = W.level, pole = W.pole, top = L.G + 1, H = pole.userData.h;
    if (p.phase === 0) {
      p.y -= 6 * dt;
      if (p.y <= top) { p.y = top; p.phase = 1; p.t = 0; }
      const k = Math.max(0, Math.min(1, (p.y - top) / Math.max(0.01, p.clearFrom - top)));
      pole.userData.flag.position.y = 1.2 + (H - 1.8) * k;
    } else if (p.phase === 1) {
      p.dir = 1; p.vx = 2.6; p.vy -= 40 * dt;
      W.moveX(p, p.vx * dt); if (W.moveY(p, p.vy * dt)) p.vy = 0;
      p.onGround = W.solidAt(Math.floor(p.x), Math.floor(p.y - 0.05));
      if (p.x >= L.castleX + 2.5) { p.phase = 2; p.t = 0; p.mesh.visible = false; A.sfx.clear(); }
    } else {
      p.t += dt;
      if (p.t < 1.7 && Math.random() < dt * 6) W.firework(L.castleX - 1 + Math.random() * 7, L.G + 5.5 + Math.random() * 4);
      if (p.t > 1.9 && !p.done) { p.done = true; SM.G.onClearDone(); }
    }
  }

  function animate(dt) {
    const ud = p.mesh.userData, sp = Math.abs(p.vx);
    if (p.onGround && sp > 0.2) { p.animT += dt * (5 + sp * 2.1); p.walkAmp = Math.min(1, sp / 3.2); }
    else if (p.onGround) p.walkAmp = Math.max(0, p.walkAmp - dt * 8);
    const s = Math.sin(p.animT), a = p.walkAmp;
    if (p.onGround) {
      ud.legs[0].rotation.x = s * 0.95 * a; ud.legs[1].rotation.x = -s * 0.95 * a;
      ud.arms[0].rotation.x = -s * 0.9 * a; ud.arms[1].rotation.x = s * 0.9 * a;
      ud.body.position.y = Math.abs(Math.cos(p.animT)) * 0.035 * a;
    } else {
      const k = Math.max(-1, Math.min(1, p.vy / 14));
      ud.legs[0].rotation.x = -0.8; ud.legs[1].rotation.x = 0.55;
      ud.arms[0].rotation.x = -2.5 - k * 0.2; ud.arms[1].rotation.x = -2.2; ud.body.position.y = 0;
    }
    if (E.swimming()) {
      p.animT+=dt*9;
      for(let i=0;i<2;i++) {
        ud.arms[i].rotation.x = -1.6 + Math.sin(p.animT+i*Math.PI);
        ud.legs[i].rotation.x = Math.cos(p.animT+i*Math.PI)*0.65;
      }
    }
    ud.body.rotation.x=E.swimming()?0.44:p.skid?0.28:Math.min(0.13,sp*0.016);
    let sy = 1;
    if (p.squash > 0) { p.squash -= dt; sy = 1 - Math.sin((p.squash / 0.14) * Math.PI) * 0.18; }
    else if (!p.onGround) sy = 1 + Math.max(-0.08, Math.min(0.12, p.vy * 0.008));
    if(p.duck){
      for(const leg of ud.legs)leg.rotation.x=-1.1;
      ud.body.rotation.x=0.14;
    }
    const base = p.h / 1.1, sxz = (p.duck?1.26:base) / Math.sqrt(sy);
    ud.body.scale.set(sxz, base * sy, sxz);
    p.mesh.rotation.y += (p.dir * 0.8 - p.mesh.rotation.y) * Math.min(1, dt * 14);
    p.mesh.position.set(p.x, p.y, 0);
    if (p.star > 0) { tmpC.setHSL((performance.now() * 0.0018) % 1, 1, 0.5); for (const m of ud.all) { m.emissive.copy(tmpC); m.emissiveIntensity = 0.55; } }
    p.mesh.visible = !(p.invuln > 0 && p.state === 'play' && Math.floor(p.invuln * 18) % 2 === 0);
  }

  E.updatePlayer = function (dt, inp) {
    if (p.state === 'dead') { p.t += dt; p.vy -= 36 * dt; p.y += p.vy * dt; p.mesh.position.set(p.x, p.y, 0); p.mesh.rotation.z += dt * 7; return; }
    if (p.state === 'clear') { updateClear(dt); if (p.phase<2) animate(dt); return; }
    if (p.invuln > 0) p.invuln -= dt;
    if (p.star > 0) { p.star -= dt; if (p.star <= 0) { setStar(false); A.music(SM.G.themeMusic(), SM.G.musicSpeed()); } }
    p.fireCd -= dt;
    if(p.climb)return;
    const water=E.swimming(), ice=W.level.theme==='snow' && !E.inRoom();
    p.wasY=p.y; p.holding=inp.jump;
    if(p.power){
      p.duck=!!((!water && inp.down && p.onGround) || !W.canStand(p));
      p.h=p.duck?0.9:1.62;
    }
    const dir=Number(!!inp.right)-Number(!!inp.left);
    // Build speed on the ground. In flight preserve the takeoff speed,
    // but do not grant a full sprint to a jump from rest.
    if(p.onGround && inp.run && dir && dir*p.vx>=0)p.sprint=0.13;
    else p.sprint=Math.max(0,p.sprint-dt);
    const reversing=dir*p.vx<0, factor=p.star>0?1.14:1;
    const max=p.duck?2.8:water?(inp.run?5.2:3.35):p.onGround?(p.sprint?RUN:WALK)*factor:
      Math.max(WALK*factor,dir*p.vx);
    const accel=water?16:p.onGround?(reversing?32:!dir?20:p.sprint?15:13)*(ice?0.56:1):
      !dir?4.8:reversing?23:13.2;
    const skid=!water && p.onGround && reversing && Math.abs(p.vx)>3;
    if(skid&&!p.skid)W.dust(p.x,p.y);
    p.skid=skid;
    if (dir) p.dir=dir;
    p.vx += THREE.MathUtils.clamp(dir*max-p.vx,-accel*dt,accel*dt);
    p.jumpBuf=inp.jumpPressed?0.14:Math.max(0,p.jumpBuf-dt);
    p.coyote=p.onGround?0.105:Math.max(0,p.coyote-dt);
    p.boost=Math.max(0,p.boost-dt);
    const flow=water&&W.level.flows.find(a=>p.x>=a.x&&p.x<a.x+a.w&&(!a.top||p.y>=W.level.G+6));
    if (water) {
      p.swim=Math.max(0,p.swim-dt);
      if (p.jumpBuf>0 && p.swim===0) {
        p.vy=5.8; p.swim=0.18; p.jumpBuf=0; p.onGround=false;
        A.sfx.swim(); W.spark(p.x,p.y+0.4,0x8df5ff,3,1.2);
      }
      const sink=flow?flow.sink:0;
      p.vy=Math.max(inp.down?-5.5:-2.3-sink*0.5,p.vy-((inp.down?23:9.6)+sink)*dt);
    } else {
      if (p.jumpBuf>0 && p.coyote>0) {
        if(p.riding?.mode==='cart')p.vx=THREE.MathUtils.clamp(p.vx+p.riding.dx/dt,-RUN,RUN);
        p.cut=false; p.vy=JUMP_V+Math.max(0,Math.abs(p.vx)-WALK)*0.19;
        p.onGround=false; p.coyote=0; p.jumpBuf=0; p.riding=null; A.sfx.jump(p.power>0);
      }
      if(!inp.jump && p.vy>0 && !p.boost)p.cut=true;
      p.vy=Math.max(-24,p.vy-(p.vy>0?(p.cut&&!p.boost?GRAV_UP+63:GRAV_UP):GRAV_DOWN)*dt);
    }
    if (inp.firePressed && p.power === 2 && p.fireCd <= 0 && balls.length < 2) { shoot(); p.fireCd = 0.28; }

    const py = p.y, wasGround = p.onGround;
    if (W.moveX(p,(p.vx+(flow?flow.vx:0))*dt))p.vx=0;
    if(p.vy>0)W.reveal(p,p.vy*dt);
    const hy = W.moveY(p, p.vy * dt);
    p.onGround = false;
    if (hy) {
      if (p.vy < 0) { p.onGround = true; if (!wasGround && p.vy < -9) { p.squash = 0.14; W.dust(p.x, p.y); } }
      else {
        const ty = Math.floor(p.y + p.h + 0.01), c0 = Math.floor(p.x - p.w / 2 + 1e-4), c1 = Math.floor(p.x + p.w / 2 - 1e-4);
        let bc = -1, bd = 9;
        for (let c = c0; c <= c1; c++) { const t = W.tileAt(c, ty); if (t && Math.abs(c + 0.5 - p.x) < bd) { bd = Math.abs(c + 0.5 - p.x); bc = c; } }
        if (bc >= 0) W.hitTile(bc, ty);
      }
      p.vy = 0;
    }
    p.riding=null;
    for (const f of plats) {
      if (!f.mesh.visible || p.x+p.w/2<=f.x || p.x-p.w/2>=f.x+f.w) continue;
      const launch=f.mode==='spring' && p.onGround && p.y<=f.y && p.y>=f.y-0.5;
      if (launch || (py>=f.y-f.dy-0.045 && p.y<=f.y+Math.max(0,-f.dy)+0.001 && p.vy<=0)) {
        p.y=f.y; p.vy=0; p.onGround=true; p.riding=f; W.moveX(p,f.dx);
        if(f.mode==='cart'&&!f.trip)f.trip=dt;
        if(f.mode==='fall' && !f.drop) f.drop=dt;
        if(f.mode==='spring') {
          p.vy=22.7; p.boost=0.74; p.onGround=false; p.riding=null; p.coyote=p.jumpBuf=0;
          f.pulse=0.23; A.sfx.spring(); W.spark(p.x,p.y,0x76ffdd,7,3);
        }
      }
    }
    if (p.onGround) p.combo = 0;
    if (p.y < -3) { E.die(); return; }
    const L = W.level;
    if(water && p.y+p.h>L.G+10) {p.y=L.G+10-p.h;p.vy=Math.min(0,p.vy);}
    if (L.theme==='keep' && p.y<L.G-0.42) { E.die(); return; }
    if (E.inRoom()) p.x=THREE.MathUtils.clamp(p.x,L.room+0.45,L.room+28.55);
    if (!E.inRoom() && p.x + p.w/2 >= L.flagX - 0.001 && (!L.arena || E.boss?.hp===0)) { startClear(); return; }
    animate(dt);
  };

  E.inRoom = () => !!W.level.room && p.x>=W.level.room-0.5;
  E.swimming = () => W.level.theme==='sea' && !E.inRoom();
  E.hurt=hurt;

  E.step = function (dt, inp) {
    if (p.state==='play' && E.travel(dt,inp) && !p.climb) return;
    E.clock+=dt;
    for (const f of plats) {
      const oldX=f.x; let oldY=f.y;
      f.t+=dt;
      if(f.mode==='slide') f.x=f.x0+Math.sin(f.t*f.speed)*f.range;
      if(f.mode==='wheel'){
        f.x=f.x0+Math.cos(f.t*f.speed)*f.range;
        f.y=f.y0+Math.sin(f.t*f.speed)*f.range;
      }
      if(f.mode==='lift') f.y=f.y0+Math.sin(f.t*f.speed)*f.range;
      if(f.mode==='cart'&&f.trip){
        f.trip+=dt;
        const duration=f.range/f.speed;
        const offset=Math.min(duration,f.trip-0.35,2*duration+2-f.trip);
        f.x=f.x0+Math.max(0,offset)*f.speed;
        if(f.trip>=2*duration+2)f.trip=0;
      }
      if(f.mode==='chain'){
        if(!f.trip&&p.x>=f.trigger&&p.x<f.trigger+19)f.trip=dt;
        if(f.trip){
          f.trip+=dt;
          const age=f.trip-f.delay;
          f.mesh.rotation.z=age>-0.45&&age<0?Math.sin(62*age)*0.075:0;
          f.y=f.y0-18*Math.max(0,age)**2;
          f.mesh.visible=f.y>0;
          if(f.trip>5.5){f.trip=0;oldY=f.y=f.y0;f.mesh.visible=true;}
        }
      }
      if(f.drop) {
        f.drop+=dt;
        // Respawn must not sweep through the pit.
        if(f.drop>2.6) { f.drop=0; oldY=f.y=f.y0; }
        else f.y=f.y0-16*Math.max(0,f.drop-0.55)**2;
        f.mesh.rotation.z=f.drop?Math.sin(f.drop*46)*0.045:0;
        f.mesh.visible=f.y>0;
      }
      if(f.pulse) { f.pulse=Math.max(0,f.pulse-dt); f.mesh.scale.y=1+Math.sin(f.pulse*14)*0.6; }
      f.dx=f.x-oldX; f.dy=f.y-oldY; f.mesh.position.set(f.x+f.w/2,f.y,0);
    }
    E.updatePlayer(dt, inp);
    if(p.state!=='play') return;
    E.encounters(dt);
    for (let i = enemies.length - 1; i >= 0; i--) if (!updateEnemy(enemies[i], dt)) { W.release(enemies[i].mesh); enemies.splice(i, 1); }
    for (let i = items.length - 1; i >= 0; i--) {
      const it = items[i];
      if (!updateItem(it, dt)) { W.release(it.mesh); items.splice(i, 1); continue; }
      if (it.state==='move' && it.kind !== 'popcoin' && p.state === 'play' && W.overlap(p, it)) { collect(it); W.release(it.mesh); items.splice(i, 1); }
    }
    for (let i = balls.length - 1; i >= 0; i--) if (!updateBall(balls[i], dt)) balls.splice(i, 1);
  };
})();
