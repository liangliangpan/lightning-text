// Shared silhouettes are instanced. Only nearby moving props need per-frame work.
(function(){
  const {M,W,T}=window.SM, {box,sphere,cyl,torus,cone}=M.G, add=M.add;
  const solid=color=>new THREE.MeshStandardMaterial({color,roughness:0.63});
  const light=color=>new THREE.MeshBasicMaterial({color,toneMapped:false});
  const palette={
    // sky, horizon, abyss, turf, near and far ridges
    over: ['#318ce7','#96e2ff','#fff8cb',0x7acb42,0x61be88,0x65acc5],
    shore:['#2785df','#8de5ef','#ffda93',0xffcd72,0x4abfa9,0x64b5d5],
    sky:  ['#4975df','#a7d5ff','#ffebcf',0xffefa3,0x80bedf,0xa5ccff],
    dusk: ['#5b52ac','#ff9a87','#ffdc99',0xe8ae65,0x785991,0xb67295],
    snow: ['#418fd4','#bfe4ff','#fff1f1',0xe2ffff,0x74adcc,0x87a5cf],
    storm:['#192563','#6c5cb1','#f3acc3',0x90d3ff,0x37376e,0x494280],
    under:['#101635','#2d427f','#1b204a',0x6a98c0,0x24325a,0x324479],
    sea:  ['#2dbecb','#1164a0','#072855',0x5cdabb,0x0f6789,0x1983a5],
    keep: ['#1b1838','#913852','#fd854d',0x96716e,0x34203c,0x572440],
  };
  function cover(){
    const g=new THREE.Group(), hero=M.player();
    g.add(hero);hero.scale.setScalar(3.2);
    hero.userData.arms[1].rotation.z=2.32; hero.userData.arms[0].rotation.x=-0.66;
    hero.userData.legs[1].rotation.x=0.24;
    add(g,cyl,solid(0x15506a),0,-0.54,0,1.74,0.78,1.74);
    add(g,cyl,solid(0xffc444),0,-0.15,0,1.83,0.29,1.83).receiveShadow=true;
    add(g,cyl,light(0x68fff2),0,-0.54,0,1.75,0.075,1.75);
    for(let i=0;i<10;i++){
      const a=i*Math.PI/5;
      add(g,box,solid(0x16637b),Math.sin(a)*1.77,-0.34,Math.cos(a)*1.77,0.38,0.38,0.34).rotation.y=a;
    }
    for(const [x,y,z,r] of [[-2.05,1.5,-0.35,1.05],[1.8,3.9,0.1,1.4],[2.54,2.75,-0.2,0.88]]){
      const coin=M.coin();coin.position.set(x,y,z); coin.scale.setScalar(r);coin.rotation.z=-0.22;g.add(coin);
    }
    return g;
  }

  function build(L,g,ground){
    const kind=L.theme, [,,base,turf,near,far]=palette[kind];
    const sea=kind==='sea', keep=kind==='keep', mine=kind==='under', snow=kind==='snow';
    const high=['sky','storm'].includes(kind);
    let seed=123+L.index*963;
    const random=()=> (seed=(seed*16807)%2147483647)/2147483647;
    const batches=new Map();
    function put(geo,color,x,y,z,w,h=w,d=w,angle=0,glow=false){
      const key=geo.id*2+Number(glow);
      if(!batches.has(key))batches.set(key,{geo,glow,entries:[]});
      batches.get(key).entries.push([color,x,y,z,w,h,d,angle]);
    }
    for(const [x,y] of ground) if(y===L.G-1) {
      put(box,turf,x+0.5,1.91,-1.5,1,0.2,4.04);
      put(box,turf,x+0.5,1.78,-1.5,0.49+random()*0.38,0.085,4.04);
    }
    const low=new THREE.SphereGeometry(1,14,10);
    const hill=(x,y,z,r,h,col)=>put(low,col,x,y,z,r,h,r*0.43);
    const tower=(x,z,h,col)=>{
      put(box,col,x,h/2-1,z,4,h+2,3);
      for(let i=-1;i<=1;i++) put(box,col,x+1.43*i,h+0.38,z,1.08,0.8,3);
      for(let j=2;j<h-1;j+=3)for(const k of [-1,1])
        put(box,0xff9858,x+k*0.85,j,z+1.51,0.3,1,0.08,0,true);
    };
    const ocean=kind==='shore'||kind==='dusk';
    const floor=keep?1.42:ocean?0.5:-4.5;
    add(g,box,light(keep?0xff5229:ocean?0x289ec7:high?base:near),L.w/2,floor-0.5,-20,L.w+120,1,keep?42:36).castShadow=false;
    for(let x=-45;x<L.w+48;x+=5+random()*4) {
      const h=5+random()*9;
      if(keep){
        tower(x,-21-random()*6,h,far);
        if(random()<0.62)tower(x+4,-11,h*0.66,near);
        for(let i=0;i<12;i++)put(low,0xffbc4a,x+random()*7,1.46,-random()*19,random()*0.91,0.034,0.15,0,true);
      } else if(mine){
        put(box,near,x,5,-10,2.7,22,2);
        for(const k of [-1,1]){
          put(cone,far,x+3,6+k*6,-8,1.2,4+random()*6,1.2,k===1?Math.PI:0);
          put(cone,0x4de3ee,x+k*0.48,2.3,-5,0.46,2.5,0.62,-k*0.44);
        }
        put(cyl,0x323154,x,11,-5,0.044,7,0.044);
        put(low,0xffd580,x,7.5,-5,0.23,0.38,0.23,0,true);
      } else if(sea){
        hill(x,-3,-16,6,h,far);
        for(let k=0;k<3;k++){
          const r=x+random()*7;
          for(let i=0;i<4;i++)put(low,k===0?0xe07f97:0x22ab99,r+(i-1.5)*0.42,1.24,-6-k,0.29,1.55+random()*2.3,0.3,(1.5-i)*0.34);
        }
        for(let i=0;i<10;i++)put(torus,0x69cbde,x+random()*9,1+random()*12,-4-random()*5,0.05+random()*0.12,0.11,0.07,0,true);
      } else {
        const z=-23-random()*8;
        put(cone,far,x,h*0.5-4,z,8,h+8,6);
        if(snow||high) put(cone,0xf8fafe,x,h-(h+8)*0.13+0.06,z,2.18,(h+8)*0.26,1.63);
        if(!high) hill(x+2,-2,-12,5+random()*4,4+random()*(ocean?3:6),near);
        const cloudY=(high&&random()<0.5?0:8)+random()*5;
        for(let i=0;i<4;i++)hill(x+i*1.05,cloudY-(i-1.5)**2*0.22,-10,1.32,1.1-random()*0.56,kind==='storm'?0x9b91cc:0xffffff);
        if(!high && !ocean && x>=0 && x<L.mainEnd && W.tileAt(Math.floor(x),1)){
          for(let j=0;j<3;j++)hill(x+j*0.58,2.04,-2.85,0.55,0.45+random()*0.66,snow?0xe5fcff:0x49b462);
          for(let j=0;j<4;j++)put(low,j%2?0xffffff:0xffdc5d,x+j*0.38,2.36,-2.4,0.097);
        }
      }
    }
    const mills=[];
    if(!mine&&!sea&&!keep){
      for(let x=8;x<L.w+12;x+=23+random()*18){
        if(L.plats.some(f=>f.mode==='chain'&&Math.abs(x-f.x)<7))continue;
        if(high||ocean) {
          put(low,kind==='dusk'?0xffcd73:0xff825f,x,7.6,-14,1.36,1.62,1.36);
          put(low,0xffedb2,x,7.6,-14,1.37,0.59,1.37);
          put(cyl,0x86534b,x,5.52,-14,0.45,0.6,0.45);
          for(const k of [-1,1])put(cyl,0x4e5377,x+k*0.36,6,-14,0.036,0.93,0.036);
        } else {
          put(cyl,0xffedbe,x,2.8,-8,1.03,4.8,1.03);
          put(cone,snow?0x329bb9:0xe36742,x,6,-8,1.38,1.95,1.38);
          mills.push(x);
          put(low,0x915f41,x,5.3,-6.74,0.26);
        }
      }
    }
    // A landmark is part of the background batch. Only the hands, flywheel
    // and lanterns have their own transforms, and only animate when nearby.
    const props=[];
    function prop(x,y,z,kind){
      const m=new THREE.Group();g.add(m);m.position.set(x,y,z);
      m.name=kind;props.push(m);return m;
    }
    if(L.dial){
      const x=L.dial-5.65;
      put(box,0x574769,x,5,-8,6.5,17,2);
      put(cone,0x38405f,x,15,-8,5,5,4);
      put(low,0x343459,x,9,-6.8,2.96,2.96,0.28);
      put(torus,0xda9863,x,9,-6.45,2.83,2.83,0.65);
      for(let j=0;j<12;j++){
        const a=j*Math.PI/6;
        put(box,0xffdb93,x+2.27*Math.sin(a),9+2.27*Math.cos(a),-6.3,
          0.13,j%3?0.34:0.63,0.18,-a,true);
      }
      const hands=prop(x,9,-6.1,'clock'),gold=light(0xffcf76);
      add(hands,box,gold,0,0.94,0,0.12,2.16,0.12);
      const hour=prop(x,9,-6.12,'hour');
      add(hour,box,gold,0.68,0,0,1.48,0.22,0.13);
      add(hands,sphere,solid(0xda704a),0,0,0.12,0.25);
    }
    if(L.wreck){
      const x=L.wreck;
      for(let i=0;i<4;i++)
        put(box,i%2?0x514469:0x654b63,x,2+i*0.78,-6,10+i*2,0.81,0.95,-0.13);
      for(let j=-3;j<=3;j++)put(torus,0xf7ba65,x+2*j,3.77-j*0.26,-5.3,0.34);
      put(box,0x613958,x+0.52,7.6,-6,0.34,9,0.46,-0.13);
      put(box,0x875563,x+1,10.4,-6,7,0.16,0.28,-0.13);
      for(let j=0;j<5;j++)put(box,0x85bac0,x+1.3+j*0.19,10-j*0.78,-5.72,5-j*0.5,0.8,0.24,-0.13);
      const lightbox=prop(x-5.8,5.8,-5,'wreck');
      add(lightbox,sphere,light(0xfcd991),0,0,0,0.32,0.49,0.32);
      add(lightbox,torus,solid(0x99685e),0,0,0,0.46,0.66,0.36);
    }
    const bridge=L.plats.find(f=>f.mode==='chain');
    if(bridge){
      const x=bridge.x+9;
      for(const side of [-1,1]){
        put(box,near,x+side*9,4,-7,1.5,15,1.8);
        put(cone,0xcf635b,x+side*9,12,-7,1.46,2.4,1.46);
      }
      for(let j=-8;j<=8;j++){
        const y=6+j*j*0.06;
        put(box,near,x+j,y,-7,1.49,0.2,0.26,Math.atan(j*0.12));
        put(box,far,x+j,y/2,-7,0.095,y,0.1);
        put(low,0xffbc82,x+j,y,-6.72,0.14,0.14,0.14,0,true);
      }
    }
    for(const f of L.plats)if(f.mode==='cart'){
      const x=f.x+8;
      const wheel=prop(x,6.4,-5.2,'wheel'),brass=solid(0xad6541);
      add(wheel,torus,brass,0,0,0,3.25,3.25,1.7);
      add(wheel,torus,light(0x6098ac),0,0,0.24,2.86,2.86,0.5);
      add(wheel,sphere,brass,0,0,0.1,0.8,0.8,0.47);
      for(let i=0;i<4;i++)add(wheel,box,brass,0,0,0,0.28,6.4,0.35).rotation.z=i*0.785;
      for(const d of [-1,1])put(box,near,x+2*d,2.4,-5.6,1.1,10,0.85,d*0.45);
      put(box,0xd18957,f.x+8,f.y-1.04,0,16,0.19,1);
      for(let j=0;j<16;j++)put(box,0x653a43,f.x+j+0.5,f.y-1.22,0,0.28,0.22,1.42);
    }
    const tmp=new THREE.Object3D(), color=new THREE.Color();
    for(const {geo,glow,entries} of batches.values()){
      const batch=new THREE.InstancedMesh(geo,glow?light(0xffffff):solid(0xffffff),entries.length);
      entries.forEach(([c,x,y,z,w,h,d,a],i)=>{
        tmp.position.set(x,y,z);tmp.scale.set(w,h,d);tmp.rotation.z=a;tmp.updateMatrix();
        batch.setMatrixAt(i,tmp.matrix);batch.setColorAt(i,color.set(c));
      });
      batch.receiveShadow=geo===box&&!glow;g.add(batch);
    }
    // One small draw for weather, one for the nearby turning blades.
    const blades=mills.length?new THREE.InstancedMesh(box,solid(0xfff5d7),mills.length*4):null;
    if(blades){blades.frustumCulled=false;g.add(blades);}
    const rain=kind==='storm', night=kind==='dusk'||mine;
    const drift=snow||rain||keep||night||sea;
    const motes=drift?new THREE.InstancedMesh(box,light(keep?0xffb854:night?0xffef86:0xcaf9ff),32):null;
    if(motes){motes.frustumCulled=false;g.add(motes);}
    function atmosphere(t,focus){
      if(blades){
        let n=0;
        tmp.scale.set(0.43,2.6,0.14);
        for(const x of mills){
          if(Math.abs(x-focus)>W.halfW*2+8)continue;
          for(let j=0;j<4;j++){
            const a=j*Math.PI/2+0.5+t*0.45;
            tmp.position.set(x-Math.sin(a)*1.42,5.3+Math.cos(a)*1.42,-6.88);
            tmp.rotation.z=a;tmp.updateMatrix();blades.setMatrixAt(n++,tmp.matrix);
          }
        }
        blades.count=n;blades.instanceMatrix.needsUpdate=true;
      }
      if(!motes)return;
      const span=W.halfW*3.6;
      for(let i=0;i<32;i++){
        const phase=i*6.51+t,fall=rain?9:snow?1.25:keep?-1.6:sea?-0.82:-0.21;
        const size=rain?0.035:0.064+0.032*Math.sin(phase*2);
        const y=((i*4.93-t*fall*(1+i%4*0.09))%14+14)%14;
        let x=i*17.34+Math.sin(phase)*0.48-(rain?2.7*t:0);
        x+=span*Math.round((focus-x)/span);
        tmp.position.set(x,y,-3-i%5);
        tmp.scale.set(size,rain?0.42:size,size);
        tmp.rotation.z=rain?-0.28:phase;tmp.updateMatrix();motes.setMatrixAt(i,tmp.matrix);
      }
      motes.instanceMatrix.needsUpdate=true;
    }
    const wheels=L.plats.filter(a=>a.mode==='wheel').map(a=>{
      const rim=new THREE.Group();g.add(rim);
      rim.position.set(a.x+a.w/2,a.y,-0.84);
      const silver=solid(0x78badb),brass=solid(0xfba549);
      add(rim,torus,silver,0,0,0,a.range,a.range,0.58);
      for(let j=0;j<4;j++)add(rim,box,silver,0,0,0,a.range*2,0.13,0.14).rotation.z=j*Math.PI/4;
      add(rim,cyl,brass,0,0,0.18,0.28,0.29,0.28).rotation.x=Math.PI/2;
      add(rim,sphere,brass,a.range,0,0.16,0.2);
      return {rim,a};
    });
    const beams=L.rotors.map(r=>{
      const beam=new THREE.Group();g.add(beam);beam.position.set(r.x,r.y,0);
      add(beam,cyl,solid(0x4d405e),0,0,-0.34,0.44,0.46,0.44).rotation.x=Math.PI/2;
      add(beam,box,solid(0xed661e),0.26*r.length,0,0,0.52*r.length,0.09,0.09);
      for(let k=0;k<=r.length;k++){
        add(beam,sphere,light(0xff411a),k*0.52,0,0,0.244);
        add(beam,sphere,light(0xffe686),k*0.52,0,0.15,0.14);
      }
      return beam;
    });
    const switches=(L.arena?.nodes||[]).map(node=>{
      const ring=add(g,torus,light(0xffc05b),node.x,node.y,-0.15,0.61);
      const crystal=add(g,box,light(0x5c5b80),node.x,node.y,0,0.54,0.54,0.54);
      return {node,ring,crystal};
    });
    for(const a of L.forks)for(const high of [false,true]){
      const pass=high===a.upper,y=L.G+(high?5.3:1.3),x=a.x;
      for(const dx of [-3,0]){
        const color=light(pass?0x58ffd4:0xff7957);
        add(g,torus,color,x+dx,y,-0.45,0.68);
        for(const s of [-1,1])
          add(g,box,color,x+dx,y+(pass?s*0.14:0),-0.41,pass?0.46:0.88,0.11,0.12).rotation.z=-s*0.78;
      }
    }
    const bars=L.lock?new THREE.Group():null;
    if(bars){
      g.add(bars);bars.position.set(L.lock+0.5,L.G,0);
      const bronze=solid(0x9d5141),gold=light(0xffb637);
      for(const x of [-0.36,0,0.36])add(bars,cyl,bronze,x,1.5,0,0.11,3,0.11);
      for(const y of [0.15,2.85])add(bars,box,gold,0,y,0,1,0.18,0.6);
      add(bars,torus,gold,0,1.35,0.32,0.41);
      add(bars,box,light(0xff6948),0,1.35,0.32,0.35,0.35,0.23).rotation.z=0.785;
    }
    const currents=L.flows.map(a=>{
      const bubbles=new THREE.Group();g.add(bubbles);
      const foam=light(0x8ee1fc);
      for(let k=0;k<18;k++){
        const droplet=add(bubbles,torus,foam,a.x+random()*a.w,L.G+(a.top?6+random()*3:random()*9),-1.1,0.07+random()*0.085);
        droplet.userData.start=droplet.position.clone();
      }
      for(let j=0;j<3;j++)for(const s of [-1,1]){
        add(g,box,foam,a.x+1+j*3,L.G+(a.top?8:6)+s*0.19,-1,0.62,0.085,0.09).rotation.z=-s*Math.sign(a.vx)*0.72;
      }
      return bubbles;
    });
    const lamps=L.checkpoints.map(x=>{
      add(g,cyl,solid(0x1a516d),x,3,-0.72,0.065,2,0.065);
      add(g,torus,solid(0xffd44b),x,4.14,-0.72,0.41);
      return add(g,box,light(0xe4f6ff),x,4.14,-0.72,0.4,0.4,0.4);
    });
    if(L.cloud){
      for(let x=L.room;x<L.w;x+=4){
        const cloud=M.cloud();cloud.position.set(x,2.9+random()*2,-5);
        cloud.scale.setScalar(1.4);g.add(cloud);
      }
    }
    const glints=L.hidden.map(a=>add(g,box,light(0xffe59c),a.x+0.5,a.y+0.44,0,0.12,0.12,0.12));
    const markers=L.portals.map(a=>{
      const color=light(a.kind==='skip'?0xfb89ff:0xffd348),tip=new THREE.Group();g.add(tip);
      if(a.vine){
        const leaf=solid(0x66cb3e);
        add(g,cyl,solid(0x187446),a.x,a.y+3.8,-0.28,0.095,7.6,0.095);
        for(let i=0;i<13;i++){
          const sign=i%2?1:-1;
          add(g,sphere,leaf,a.x+sign*0.28,a.y+0.34+i*0.57,-0.16,0.38,0.14,0.2).rotation.z=sign*0.55;
        }
        add(g,torus,color,a.x,a.y+7.55,0,0.42);
        tip.rotation.z=Math.PI;
      }else if(a.side){
        add(g,cyl,solid(0x177142),a.x+1.98,a.y+1,0,0.90,0.04,0.90).rotation.z=Math.PI/2;
        add(g,torus,color,a.x+0.2,a.y+1,0,0.97,0.97,0.58).rotation.y=Math.PI/2;
        tip.rotation.z=Math.PI/2;
      }else add(g,torus,color,a.x,a.y-0.19,0,0.96,0.96,0.66).rotation.x=Math.PI/2;
      for(const s of [-1,1])add(tip,box,color,s*0.16,0,0,0.43,0.12,0.12).rotation.z=s*0.56;
      tip.position.set(a.x-(a.side?0.86:0),a.y+1,0.4);return tip;
    });
    const vents=L.vents.map(v=>{
      const grate=add(g,cyl,light(0x422941),v.x,v.y+0.03,0,0.46,0.08,0.46);
      const fire=new THREE.Group();g.add(fire);fire.position.set(v.x,v.y,0);
      add(fire,cone,light(0xff5d20),0,0.5,0,0.46,1,0.46);
      add(fire,cone,light(0xffed6d),0,0.34,0.23,0.28,0.68,0.26);
      return {v,grate,fire};
    });
    const warning=L.arena?new THREE.Group():null;
    if(warning){
      g.add(warning);
      const amber=light(0xffbc3f);
      for(let i=0;i<4;i++)for(const s of [-1,1])
        add(warning,box,amber,1.5+i*0.82,s*0.14,0,0.45,0.09,0.1).rotation.z=-s*0.73;
    }
    const danger=add(g,torus,light(0xff5535),0,2.1,0,1.18,0.51,0.38);
    danger.rotation.x=Math.PI/2;
    const guide=L.arena?add(g,box,light(0xffb552),0,7.55,-0.55,0.09,11,0.09):null;
    const shadow=add(g,new THREE.PlaneGeometry(1.3,0.78),
      new THREE.MeshBasicMaterial({map:T.k.shadowBlob,transparent:true,depthWrite:false}));
    shadow.rotation.x=-Math.PI/2;shadow.castShadow=false;
    const introBlocks=[7,8,9].map(x=>W.tileAt(x,5)?.mesh).filter(Boolean);
    return t=>{
      const {E,G}=SM, p=E.p, b=E.boss;
      const home=W.cover.visible;
      atmosphere(t,home?7:W.camera.position.x);
      for(const m of props){
        m.visible=Math.abs(m.position.x-W.camera.position.x)<W.halfW*1.7+10;
        if(!m.visible)continue;
        if(m.name==='wreck')m.position.y=5.8+0.25*Math.sin(t*2);
        else m.rotation.z=E.clock*(m.name==='wheel'?-0.61:m.name==='hour'?-0.019:-0.23);
      }
      for(const {rim,a} of wheels)rim.rotation.z=E.clock*a.speed;
      beams.forEach((o,i)=>o.rotation.z=E.rotorAngle(L.rotors[i]));
      for(const {node,ring,crystal} of switches){
        ring.visible=crystal.visible=!b||b.hp>0;
        const active=E.liveSwitch(b)===node;
        ring.material.color.set(active?0xffffff:0x826576);
        crystal.material.color.set(active?0x49ffe1:0x665778);
        crystal.rotation.set(0,E.clock*1.7,Math.PI/4);
      }
      if(bars)bars.visible=!p.unlockedGate;
      currents.forEach((group,i)=>{
        const a=L.flows[i];
        for(const bubble of group.children){
          const v=bubble.userData.start;
          bubble.position.x=a.x+((v.x-a.x+E.clock*a.vx)%a.w+a.w)%a.w;
          bubble.position.y=L.G+((v.y-L.G-E.clock*a.sink)%9+9)%9;
        }
      });
      for(const block of introBlocks)block.visible=!home;
      if(home) {
        const hero=W.cover.children[0];
        hero.userData.head.rotation.z=0.08*Math.sin(t*1.7);
        hero.userData.arms[1].rotation.z=2.35+Math.sin(t*3.6)*0.24;
        W.cover.position.set(7.34+Math.min(3.45,W.camera.aspect*1.62),2.04+Math.sin(t*1.8)*0.055,2.12);
        for(const item of W.cover.children.slice(-3))item.rotation.y=t*1.5+item.position.x;
      }
      lamps.forEach(o=>{
        o.material.color.set(o.position.x<=G.checkpoint?0x3affbc:0xe4f6ff);
        o.rotation.set(0,t*1.8,Math.PI/4);
      });
      glints.forEach((o,i)=>{
        o.visible=!L.hidden[i].found&&Math.sin(t*3)>0.65;o.rotation.z=t*2;
      });
      markers.forEach((o,i)=>{
        const a=L.portals[i],pulse=Math.sin(5*t)*0.16;
        if(a.side)o.position.x=a.x-0.86+pulse;
        else o.position.y=a.y+(a.vine?2.1:0.91)+pulse;
      });
      for(const {v,grate,fire} of vents){
        fire.visible=v.height>0;
        fire.scale.y=v.height||0.001;
        grate.material.color.set(v.warning?(Math.sin(t*32)>0?0xff4d15:0xffde5a):0x311b34);
      }
      if(warning){
        warning.visible=!!b?.hp&&b.phase==='warn'&&!E.aimed(b.attack);
        if(warning.visible){
          warning.position.set(b.x,L.G+(E.dashes(b.attack)?0.28:0.69),0.52);
          warning.scale.x=b.dir*(0.95+Math.sin(E.clock*18)*0.08);
        }
      }
      danger.visible=!!b?.hp && E.aimed(b.attack) && b.phase!=='rest';
      if(danger.visible)danger.position.x=b.target;
      if(guide){
        guide.visible=danger.visible&&!E.leaps(b.attack)&&b.phase==='warn';
        if(guide.visible){guide.position.x=b.target;guide.scale.x=0.1+0.06*Math.sin(E.clock*32);}
      }
      let floor=-1;
      for(let y=Math.floor(p.y)-1;y>=0;y--)if(W.tileAt(Math.floor(p.x),y)){floor=y+1;break;}
      for(const f of E.lists.plats)if(f.mesh.visible&&f.x<=p.x&&p.x<=f.x+f.w&&f.y<=p.y+0.01)floor=Math.max(floor,f.y);
      shadow.visible=!home && floor>=0 && p.state==='play'&&!p.transit;
      shadow.position.set(p.x,floor+0.027,0);
      shadow.material.opacity=Math.max(0.35,1-0.07*(p.y-floor));
    };
  }
  SM.scenery={palette,cover,build};
})();
