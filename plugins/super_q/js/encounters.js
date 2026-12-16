// Pipe transitions, hazards and the eight core guardians.
(function(){
  const {E,W,M,audio:A} = window.SM;
  E.portalAt=()=>{
    const p=E.p;
    if(!p.onGround||p.transit)return;
    return W.level.portals.find(a=>Math.abs(a.x-p.x-(a.side?p.w/2:0))<(a.side?0.04:0.78)&&Math.abs(a.y-p.y)<0.03);
  };
  E.travel = function(dt, input) {
    const p=E.p, L=W.level;
    const gate=E.portalAt();
    if(!gate&&!p.transit)p.portalLock=false;
    if(gate?.vine && input.up && !p.portalLock)p.climb=gate;
    if(p.climb){
      const vine=p.climb;
      if(input.left||input.right||input.jumpPressed){
        p.climb=null; p.vy=input.jumpPressed?12:0;p.jumpBuf=0;
        p.onGround=false; p.coyote=0;
      }else{
        p.x=vine.x;p.vx=p.vy=p.coyote=p.jumpBuf=0;p.onGround=false;
        p.y=Math.max(L.G,p.y+dt*(input.down?-6:input.up?5:0));
        p.mesh.visible=true;p.mesh.rotation.y=Math.PI;
        p.mesh.position.set(p.x,p.y,0);
        const {arms,legs}=p.mesh.userData;
        for(let i=0;i<2;i++){
          const stride=Math.sin(p.y*6+i*Math.PI);
          arms[i].rotation.x=-2.2+stride*0.75;legs[i].rotation.x=-0.35-stride*0.55;
        }
        if(p.y>=vine.y+7.2){
          p.climb=null;p.transit={portal:vine,t:0};p.portalLock=true;A.sfx.bell();
        }else if(input.down&&p.y<=L.G){p.climb=null;p.onGround=true;}
        return true;
      }
    }
    p.entering=gate?.side && input.right ? p.entering+dt:0;
    if(gate&&!gate.vine&&!p.portalLock&&(gate.side?p.entering>0.18:input.down)){
      p.transit={portal:gate,t:0};p.portalLock=true;
      p.vx=p.vy=p.jumpBuf=0;p.riding=null;A.sfx.pipe();
    }
    if (!p.transit) return false;
    const route=p.transit, a=route.portal;
    route.t+=dt;
    const f=Math.min(1,route.t/0.55);
    if (f<0.5) {
      if(a.side)p.mesh.position.set(a.x-p.w/2+f*3,a.y,0);
      else p.mesh.position.set(a.x,a.vine?p.y+f*4:a.y-f*3.7,0);
    } else {
      if (!route.moved) {
        if(a.kind==='skip') { SM.G.warpTo(a.to); return true; }
        route.moved=true; p.x=a.to; p.y=L.G+0.001;
        p.invuln=Math.max(p.invuln,1.1);
        SM.G.focus(); SM.G.playMusic();
      }
      p.mesh.position.set(p.x,p.y+Math.sin((f-0.5)*Math.PI*2)*0.8,0);
    }
    if(f===1) p.transit=null;
    return true;
  };

  const patterns=[
    ['dash'], ['pulse','dash'], ['leap','dash'], ['dash','pair','dash'],
    ['leap','pulse','dash'], ['pair','leap','dash'], ['leap','dash','pair','pulse'],
    ['dash','pair','leap','dash','leap']
  ];
  SM.guardNames=['铜铃','涡轮','飞岩','双炬','晚星','霜刃','雷鸣','日蚀'];
  function startGuard(a){
    const mesh=M.drone('guard',a.rank);
    W.lg.add(mesh);
    E.boss={...a,mesh,x:a.right-3,y:W.level.G,w:1.95,h:1.85,dir:-1,phase:'rest',
      count:0,remaining:1.1,shield:0,max:a.hp,attack:'', flash:0,circuit:0};
    A.sfx.alarm(); SM.G.playMusic();
  }
  function removeBolts() {
    for (const o of E.bolts) W.release(o.mesh);
    E.bolts.length=0;
  }
  E.hitBoss=function(shutdown=false){
    const b=E.boss;
    if(!b?.hp || (b.shield>0&&!shutdown))return;
    b.hp=shutdown?0:b.hp-1; b.shield=1.35; b.flash=0.24;
    A.sfx.clang(); W.spark(b.x,b.y+1.5,0xffcd54,14,5);
    SM.G.addScore(b.hp?500:3000);
    W.popup(b.x,b.y+2.3,b.hp?'500':'3000');
    if(!b.hp) {
      b.mesh.visible=false; removeBolts(); W.firework(b.x,b.y+2); SM.G.playMusic();
    }
  };
  function fire(b) {
    const mesh=M.fireball(); mesh.scale.setScalar(1.55); W.lg.add(mesh);
    E.bolts.push({x:b.x,y:b.y+0.48,vx:b.dir*(4.3+b.rank*0.29),w:0.46,h:0.43,mesh});
    A.sfx.fire();
  }
  function guardStep(b,dt) {
    const p=E.p;
    p.x=THREE.MathUtils.clamp(p.x,b.left,b.right); p.mesh.position.x=p.x;
    b.remaining-=dt; b.shield=Math.max(0,b.shield-dt); b.flash=Math.max(0,b.flash-dt);
    if(b.remaining<=0) {
      if(b.phase==='rest'){
        b.phase='warn'; b.remaining=0.96-b.rank*0.045;
        const list=patterns[b.rank]; b.attack=list[b.count++%list.length];
        b.dir=b.x>p.x?-1:1;
        if(b.attack==='dash') b.dir=b.x>(b.left+b.right)/2?-1:1;
        b.target=THREE.MathUtils.clamp(p.x,b.left+1.2,b.right-1.2);
        A.sfx.alarm(b.attack);
      } else if(b.phase==='warn') {
        b.phase='move'; b.from=b.x;
        if(b.attack==='dash') b.target=b.dir===1?b.right-1.3:b.left+1.3;
        b.duration=b.remaining=b.attack==='dash'?2.25-b.rank*0.13:b.attack==='leap'?1.15:1.04;
        if(b.attack==='pulse'||b.attack==='pair') fire(b);
        b.second=b.attack==='pair';
      } else {
        if(b.attack==='leap') { W.dust(b.x,b.y); A.sfx.bump(); }
        b.y=W.level.G; b.phase='rest'; b.remaining=1.46-b.rank*0.08;
      }
    }
    if(b.phase==='move'){
      const t=1-b.remaining/b.duration;
      if(b.attack==='dash'||b.attack==='leap') b.x=b.from+(b.target-b.from)*t;
      if(b.attack==='leap') b.y=W.level.G+Math.sin(t*Math.PI)*4.2;
      if(b.second&&t>0.83){fire(b); b.second=false;}
    }
    const m=b.mesh, warn=b.phase==='warn';
    m.position.set(b.x,b.y,0);
    m.rotation.y=b.dir*0.67;
    m.userData.body.scale.y=warn?0.88+Math.sin(E.clock*32)*0.05:1;
    m.userData.glow.emissive.set(warn?0xff3b05:0x19e9ff);
    m.userData.main.emissive.set(b.flash?0xfff4aa:warn?0x852312:0);
    const node=E.liveSwitch(b);
    if(node && Math.abs(p.x-node.x)<0.77 && p.y+p.h>=node.y-0.4 && p.y<node.y+0.4){
      A.sfx.bell();W.spark(node.x,node.y,0x76ffdd,14,4);
      if(++b.circuit===b.nodes.length){E.hitBoss(true);return;}
    }
    if (W.overlap(p,b)) {
      if(p.star>0 || (p.vy<=0 && p.wasY>b.y+b.h-0.34)){
        E.hitBoss(); p.cut=false; p.vy=p.holding?17:13; p.boost=0.25; p.y=b.y+b.h;
        p.coyote=0; p.onGround=false; p.vx=p.x>b.x?3:-3;
      } else if (b.flash<=0) E.hurt();
    }
    for(let i=E.bolts.length-1;i>=0;i--){
      const o=E.bolts[i]; o.x+=o.vx*dt; o.mesh.position.set(o.x,o.y+0.19,0);
      const hit=W.overlap(p,o);
      if(hit || o.x<b.left || o.x>b.right){
        if(hit) E.hurt();
        W.release(o.mesh); E.bolts.splice(i,1);
      }
    }
  }

  // Crystals activate after the first telegraph. Late guardians require a return trip.
  E.liveSwitch=b=>b?.hp && (b.count>1||b.count===1&&b.phase!=='warn') ? b.nodes[b.circuit] : null;
  E.rotorAngle=r=>E.clock*r.speed;
  E.encounters=function(dt){
    const p=E.p, L=W.level, G=SM.G;
    if(E.inRoom()) return;
    for(const x of L.checkpoints) if(p.x>=x && x>G.checkpoint){
      G.savePoint(x); A.sfx.bell(); W.spark(x,L.G+1,0x52ffda,10,3);
    }
    for(const v of L.vents){
      const cycle=(E.clock+v.offset)%v.period;
      v.warning=cycle>v.period-0.78;
      v.height=cycle<1.03 ? 2.22*Math.min(1,cycle*6,(1.03-cycle)*6) : 0;
      if(v.height>0 && Math.abs(p.x-v.x)<0.57 && p.y<v.y+v.height && p.y+p.h>v.y) E.hurt();
    }
    for(const r of L.rotors){
      if(Math.abs(r.x-p.x)>4)continue;
      const angle=E.rotorAngle(r);
      for(let k=0;k<=r.length;k++){
        const x=r.x+Math.cos(angle)*k*0.52,y=r.y+Math.sin(angle)*k*0.52;
        if(Math.abs(x-p.x)<0.48&&p.y<y+0.19&&p.y+p.h>y-0.19){E.hurt();break;}
      }
    }
    for(const fork of L.forks){
      if(p.x<fork.x||p.x>=fork.x+0.5||(p.y>L.G+3.5)===fork.upper)continue;
      p.x=fork.x-10.5;p.y=L.G;p.vx=p.vy=p.jumpBuf=0;p.riding=null;p.onGround=true;
      p.mesh.position.set(p.x,p.y,0);G.focus();A.sfx.pipe();W.spark(p.x,p.y+1,0xffac44,10,3);
    }
    if(L.arena && !E.boss && p.x>=L.arena.left) startGuard(L.arena);
    if(E.boss?.hp) guardStep(E.boss,dt);
  };
})();
