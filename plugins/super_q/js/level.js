// 关卡数据：用构建器 API 描述，h 表示"离地面高度（格）"
(function () {
  const SM = (window.SM = window.SM || {});
  const G = 2;   // 地面厚度（格）
  const H = 15;  // 关卡总高度（格）

  function LB(w, theme) {
    this.w = w; this.H = H; this.G = G; this.theme = theme || 'over';
    this.t = new Array(w * H).fill(null);
    this.pipes = []; this.items = []; this.enemies = []; this.plats = [];
    this.flagX = w - 20; this.castleX = w - 14; this.startX = 3.5;
  }
  LB.prototype.set = function (c, ty, tile) { if (c >= 0 && c < this.w && ty >= 0 && ty < H) this.t[ty * this.w + c] = tile; };
  LB.prototype.get = function (c, ty) { return c >= 0 && c < this.w && ty >= 0 && ty < H ? this.t[ty * this.w + c] : null; };
  LB.prototype.ground = function (x0, x1) { for (let c = x0; c <= x1; c++) for (let ty = 0; ty < G; ty++) this.set(c, ty, { type: 'ground' }); };
  LB.prototype.brick = function (x, h, content) { this.set(x, G + h, { type: 'brick', content: content || null }); };
  LB.prototype.q = function (x, h, content) { this.set(x, G + h, { type: 'q', content: content || 'coin' }); };
  LB.prototype.hard = function (x, h) { this.set(x, G + h, { type: 'hard' }); };
  LB.prototype.row = function (type, x0, x1, h, content) { for (let x = x0; x <= x1; x++) this[type](x, h, content); };
  LB.prototype.pipe = function (x, h, side=false) {
    for (let i = 0; i < h; i++) { this.set(x, G + i, { type: 'pipe' }); this.set(x + 1, G + i, { type: 'pipe' }); }
    this.pipes.push({ x, h, side });
  };
  LB.prototype.coin = function (x, h) { this.items.push({ kind: 'coin', x: x + 0.5, y: G + h }); };
  LB.prototype.coinRow = function (x0, x1, h) { for (let x = x0; x <= x1; x++) this.coin(x, h); };
  LB.prototype.coinArc = function (x0, n, h) { for (let i = 0; i < n; i++) this.coin(x0 + i, h + Math.round(Math.sin((i / (n - 1)) * Math.PI) * 2)); };
  LB.prototype.goomba = function (x) { this.enemies.push({ kind: 'goomba', x, y: G }); };
  LB.prototype.koopa = function (x) { this.enemies.push({ kind: 'koopa', x, y: G }); };
  // 阶梯：dir=1 递增，dir=-1 递减
  LB.prototype.stairs = function (x, n, dir) {
    for (let i = 0; i < n; i++) for (let j = 0; j <= i; j++) this.hard(dir > 0 ? x + i : x + n - 1 - i, j);
  };
  LB.prototype.platform = function (x, h, w, range, speed) { this.plats.push({ x, y: G + h, w, range, speed }); };
  LB.prototype.ceil = function (x0, x1, h) { for (let c = x0; c <= x1; c++) this.set(c, G + h, { type: 'ceil' }); };
  LB.prototype.flag = function (x) { this.flagX = x; this.hard(x, 0); };
  LB.prototype.castle = function (x) { this.castleX = x; };
  SM.LB = LB;

  // Each letter is a hand placed obstacle phrase. | marks a safe checkpoint.
  // The two digits address a course, never a random seed.
  SM.regions = ['晨风原野','珊瑚海岸','浮空群岛','赤铜矿脉','落日港湾','霜星高地','雷鸣天际','余烬王国'];
  const routes = [
    ['风车小径','over', 'rOUj|GPA'],
    ['灯火矿道','under','ONks|lPTG'],
    ['棉花云梯','sky',  'AjUG|sBWA'],
    ['炉心门廊','keep', 'rBt|GVP'],

    ['潮汐阶地','shore','OPHm|GUWT'],
    ['浅海花园','sea',  'abuc|dweb'],
    ['礁石栈道','shore','PWAQ|osHT'],
    ['涨潮闸门','keep', 'SjV|PZtG'],

    ['信风航站','sky',  'MCRA|KWIl'],
    ['萤石回廊','under','HNTP|GCYBQ'],
    ['薄云踏板','sky',  'FAoW|MCRSI'],
    ['空中熔炉','keep', 'WTVB|ZnHS'],

    ['铜轨隧道','under','NGiC|QTYyK'],
    ['支流迷宫','sea',  'ecuw|axbez'],
    ['断桥快车','over', 'TDms|BQqCM'],
    ['焰轮工坊','keep', 'VZGL|tXDv'],

    ['落日飞渡','shore','AWkHU|KMyI'],
    ['沉船航道','sea',  'cxwub|gazdf'],
    ['塔顶来信','dusk', 'IMpJl|PRsKF'],
    ['晚钟堡垒','keep', 'GZXD|QHVoJ'],

    ['星霜雪坡','snow', 'BASPU|InHDF'],
    ['极夜洋流','sea',  'dhgfw|bzuah'],
    ['水晶天井','under','CNkly|FYKJS'],
    ['冰火之门','keep', 'ToJZ|sXLVH'],

    ['天际浮标','sky',  'mDMFR|CJWnI'],
    ['回声钟楼','dusk', 'JHSyC|BRplMH'],
    ['雷云接力','storm','FJRWn|MqIFST'],
    ['脉冲要塞','keep', 'LZXD|FoKvB'],

    ['逆流海沟','sea',  'ghwue|czhxgb'],
    ['悬日天梯','storm','slkMF|yJRCJK'],
    ['最后一班车','dusk','IQiUHK|MoJslF'],
    ['星核王庭','keep', 'XZKLD|FCvXJH'],
  ];
  SM.levelNames = routes.map((_,i) => 'WORLD ' + (1 + (i >> 2)) + '-' + (1 + i % 4));
  SM.routes = routes;
  const spans = { x:24, y:24, i:24, p:26, q:24, m:35, k:28, W:22, D:22, C:18, F:21, J:22, L:20, S:20, K:21, G:16, V:18, P:19, a:16, u:16 };
  const span = ch => ch === '|' ? 13 : (spans[ch] || 18);

  function course(index) {
    const [name, theme, route] = routes[index], region = index >> 2;
    const sea = theme === 'sea', keep = theme === 'keep';
    const end = 16 + [...route].reduce((x,ch) => x + span(ch), 0);
    const goal = end + (keep ? 26 : 16), room = goal + 33;
    const b = new LB(/[UuYR]/.test(route) ? room + 29 : goal + 17, theme);
    Object.assign(b, {index, region, name, goal, mainEnd:goal + 17, room:0, portals:[], hidden:[],rotors:[],forks:[],flows:[], vents:[], checkpoints:[], intro:[]});
    b.ground(0, b.mainEnd - 1);
    if (theme === 'under') b.ceil(0, goal-7, 10);
    if (sea) b.ceil(0, goal-6, 10);
    let x = 0;
    const hole = (offset,w) => {
      for (let c = x + offset; c < x + offset + w; c++) for (let y=0; y<G; y++) b.set(c,y,null);
    };
    const mob = (d,kind='goomba',height=0,range=2) =>
      b.enemies.push({kind, x:x+d+0.5, y:G+height, range});
    const pad = (d,h,w,mode='slide',range=0,speed=1) => {
      b.plats.push({x:x+d,y:G+h,w,mode,range,speed});
    };
    const stack = (d,w,h,base=0) => {
      for (let i=0; i<h; i++) b.row('hard',x+d,x+d+w-1,base+i);
    };
    const hint = (at,text) => b.intro.push({x:at, text});
    const block = (d,h,item) => b.q(x+d,h,item);
    const coins = (d,n,h) => b.coinRow(x+d,x+d+n-1,h);
    const pipe = (d,h) => b.pipe(x+d,h);
    const arch = (d,n,h) => b.coinArc(x+d,n,h);
    const hazard = d => b.vents.push({x:x+d+0.5,y:G+(d===11?2:0),period:3.9-region*0.13,offset:d*0.3});
    const checkpoint = d => b.checkpoints.push(x+d+0.5);
    const npc = region > 1 ? 'hopper' : 'goomba';
    const gap = region < 2 ? 2 : region < 5 ? 3 : 4;
    // Openings teach a move on safe ground before the first gap.
    const lead=6+index%4;
    if (sea) {
      coins(3,3,2);block(9,4,'power');
      stack(12,2,1+region%3);coins(12,2,3+region%3);
      if(region>2)stack(6,2,region%2+2,8-region%2);
      hint(3,'点按跳跃上浮 · 按住 ↓ 下潜');
    } else if(keep) {
      block(lead-2,3,'power');stack(11,2,1+region%3);
      if(region)arch(9,6,2+region%3);else coins(10,4,2);
      if(region>=3)stack(4,2,2,6);
      hint(3,region?'避开熔岩 · 对战前有复活灯':'前方有火焰 · 先练习踩怪');
    } else if(index===0){
      b.brick(7,3);block(8,3,'power');coins(10,3,1);
      b.get(8,G+3).starter=true;
      stack(13,2,1);coins(13,2,2);
      hint(10,'收下红色能量果 · 轻点跳过台阶');
      hint(3,'按住跳得更高 · 从下方顶亮金色方块');
    } else {
      block(lead,3,'power');
      switch(theme){
        case 'under':
          b.row('brick',lead+1,lead+3,3);stack(12,2,2+region%2);coins(10,4,4);
          b.hidden.push({x:4,y:G+3,content:'coin'});break;
        case 'shore':
          b.stairs(10,3,1);arch(9,6,4);hint(3,'海边的轮台会沿圆轨移动');break;
        case 'sky':case 'storm':
          pad(10,1.7,3,'lift',0.96,1.35);coins(10,3,3);
          if(theme==='storm')stack(14,2,3);
          hint(3,'紫色升降台 · 等它接近再起跳');break;
        case 'snow':
          b.row('hard',10,13,2);coins(10,4,0);hint(3,'雪地会滑 · 反向按键刹车');break;
        case 'dusk':
          pipe(10,2+index%2);arch(9,6,4);break;
        default:stack(10,2,1);stack(13,2,2);arch(10,5,3);
      }
    }
    const bloom=d=>b.items.push({kind:'flower',x:x+d,y:G+0.08,ready:true});
    if([1,12,22,25,30].includes(index)){
      bloom(5.1);
      hint(4,'拾取火花 · 奔跑时轻点 J 也能发射');
    }
    x=16;
    for (const ch of route) {
      switch (ch) {
        case '|':
          checkpoint(3);
          if([2,6,9,14,16,20,24,28].includes(index)){
            bloom(5.25);hint(x+4,'火花补给 · 点按 J 发射');
          }
          block(7,3,'power'); coins(9,3,sea ? 3 : 1); break;
        case 'm': { // A regular beat, then syncopated and accelerating phrases.
          const beats=region===1?[5,10,15,20,25,30]:region===3?[5,9.5,15,19.5,25,30]:[5,10.5,16,21,25.5,30];
          for(const [i,d] of beats.entries()){
            mob(d,'drum');
            if(i<5)arch(Math.floor(d)+1,4,3);
          }
          hint(x,'踩鼓后按住方向和跳跃 · 连踩六次加命');break;
        }
        case 'k':
          mob(5,'koopa',0,0.28);
          for(let i=0;i<5;i++)mob(10+i*3,'goomba',0,0.42);
          b.row('hard',x+9,x+15,3);b.row('hard',x+17,x+22,3);
          coins(10,5,4);coins(18,4,4);
          hint(x,'踩停甲壳 · 踢向一排小怪，连击加分');break;
        case 'r': // Teach the first bounce on solid ground.
          mob(7,'goomba',0,0.75);arch(4,7,2);
          b.stairs(x+12,3,1);
          hint(x,'沿金币跳起 · 踩中小怪后继续按住跳跃');break;
        case 'j': // A full practice run before the first exposed crossing.
          pad(5,1.4,4,'slide',2,1.2);coins(4,6,3);
          stack(12,3,2);coins(12,3,3);
          hint(x,'先站上移动台 · 靠岸时起跳');break;
        case 't':
          stack(4,3,1);hazard(9);stack(12,3,1);arch(6,7,3);
          hint(x,'地面变红就停步 · 等火焰落下再走');break;
        case 's': // Follow a descending ridge, with a short return climb.
          stack(2,2,2);stack(5,3,4);stack(9,2,3);stack(12,2,1);
          coins(5,3,5);coins(9,2,4);coins(12,2,2);
          if(region>=2)mob(15,'hopper',0,0.7);break;
        case 'o':
          hole(6,9);stack(4,2,2);pad(8,2,4,'lift',1.8,1.15+region*0.09);
          coins(4,2,3);arch(7,6,4);stack(15,2,1);break;
        case 'l':
          b.row('brick',x+3,x+8,3);block(5,3,'power');
          b.row('hard',x+10,x+14,5);coins(4,4,4);coins(11,3,6);
          mob(12,'koopa',0,1.4);break;
        case 'n':
          pad(3,0.42,2,'spring');hole(6,9);stack(9,3,6,-1);
          coins(9,3,6);arch(3,5,5);pad(13,2,2,'fall');break;
        case 'v':
          hazard(4);stack(7,4,3);hazard(14);coins(7,4,4);
          block(9,7,'power');break;
        case 'z':
          stack(3,2,5,5);stack(9,2,4);stack(15,2,4,6);
          mob(12,'jelly',5,1.7);coins(3,2,2);arch(6,6,4);coins(14,3,2);break;
        case 'O': // Low road, then an optional high shelf.
          mob(5); b.row('brick',x+8,x+12,3); block(9,3); block(11,3);
          block(10,7,'1up'); coins(13,3,2); break;
        case 'P':
          pipe(2,2); pipe(9,region<2?2:3); pipe(15,region<2?3:4);
          if(region){
            b.enemies.push({kind:'sprout',x:x+10,y:G+(region<2?2:3)});
            hint(x+4,'尖刺不能踩 · 等它缩回管口');
          }
          arch(4,4,3); if (region) mob(7,'koopa'); if (region>=3) mob(13); break;
        case 'B':
          mob(4,'koopa'); mob(10); if (region) mob(13); coins(6,3,1);
          if(index===1)hint(x,'踩停甲壳 · 从侧面踢出');
          b.row('brick',x+9,x+13,4); block(11,4,region>2?'star':'power'); break;
        case 'G':
          if(index===0)hint(x-2,'按住奔跑再跳 · 松开方向键缩短落点');
          hole(6,gap); arch(5,gap+2,2); b.stairs(x+10,3,1); coins(11,3,4); break;
        case 'A':
          stack(3,2,1); stack(6,2,2); b.row('hard',x+9,x+12,4); arch(8,7,5);
          mob(12,'fly',2,2); break;
        case 'T':
          pipe(3,2); b.row('brick',x+7,x+10,4); block(8,4,'power'); pipe(13,3);
          mob(11,npc); coins(6,5,6); break;
        case 'S':
          b.stairs(x+3,5,1); hole(8,gap); b.stairs(x+8+gap,5,-1);
          arch(7,gap+2,6); if (region>=2) mob(18,'koopa'); break;
        case 'C':
          hole(5,region<2?6:8); pad(6,0.6+(index%3)*0.4,region<3?5:4,'slide',1.35,1.05+region*0.09);
          coins(7,4,2); if(region>=4) mob(15); break;
        case 'F':
          hole(4,13); pad(5,1,3,'fall'); pad(10,2,2,'fall'); pad(14,1,2,'fall');
          arch(7,7,2); hint(x,'橙色踏板会掉落 · 持续向前跳'); break;
        case 'M':
          pad(4,0.42,2,'spring'); stack(9,3,5); coins(10,2,6); arch(5,5,6);
          b.stairs(x+12,3,-1); hint(x,'青色弹板自动弹起 · 在空中控制方向'); break;
        case 'W':
          if(index===2){hole(6,3);hole(13,3);}
          else hole(5,12);
          pad(6,2.3,3,'wheel',1.55,1.28+region*0.05);
          pad(12,2.3,3,'wheel',1.55,-1.28-region*0.05);
          arch(7,8,3);hint(x,'跟着轮台移动 · 在高点跳向对岸');break;
        case 'x': // The roof separates the fast current from the treasure hold.
          b.wreck=x+12;
          stack(5,14,2,4);
          b.flows.push({x:x+5,w:14,vx:2.6,sink:0,top:true});
          coins(5,14,1);coins(8,3,7);
          mob(12,'jelly',1.8,1.12);
          hint(x,'上方顺流穿越 · 舱底藏着整排金币');break;
        case 'y':
          b.lock=x+8;
          for(let j=0;j<3;j++)b.set(b.lock,G+j,{type:'gate'});
          b.row('hard',b.lock,x+19,3);stack(13,2,2,4);
          coins(10,9,0);coins(10,2,5);coins(13,2,7);
          mob(4,'koopa',0,0.42);
          if(region>=5)mob(16,'shield',0,1);
          hint(x,'火球或滚壳开闸 · 也可以跳上屋顶');break;
        case 'i': // Boarding starts a round trip. Waiting on either bank is safe.
          hole(4,16);pad(4,0.72,4,'cart',12,region<6?4.7:6.1);
          coins(6,4,1);arch(10,5,3);coins(15,4,1);
          if(region>5)mob(12,'fly',2.35,2.5);
          hint(x,'登车后松开方向 · 到站再跳下');break;
        case 'p':
          b.dial=x+12;
          stack(3,3,2);pad(7,4,3,'lift',1.45,1.32);
          stack(11,3,7);coins(11,3,8);
          pad(15,6,3,region>5?'fall':'slide');stack(19,3,3);
          coins(4,2,3);arch(16,5,6);
          hint(x,'借升降台登上钟楼 · 高处有金币');break;
        case 'q':
          hole(3,18);
          for(let j=0;j<6;j++){
            pad(3+j*3,0.35+(j%3)*0.45,2.92,'chain');
            Object.assign(b.plats.at(-1),{trigger:x+2,delay:0.8+j*(region>4?0.45:0.6)});
            coins(4+j*3,1,j%3===2?2:1);
          }
          hint(x,'红桥会从左向右坍塌 · 保持速度');break;
        case 'D':
          hole(4,14); pad(5,1.7,3,'lift',1.25,1.4); pad(10,2.2,3,'lift',1.25,-1.55);
          pad(15,1,2,'slide',0.8,1.7); coins(8,6,4); break;
        case 'J':
          stack(3,2,2); hole(5,12); pad(7,2,2,'fall'); pad(12,2.6,3,'slide',1.1,1.6);
          arch(10,6,4); mob(19,'fly',1.5,2); break;
        case 'K':
          stack(3,2,1); hole(5,region<5?4:5); stack(9,3,1); hole(12,gap); arch(4,6,3);
          arch(11,gap+2,2); hint(x,'按住奔跑起跳 · 越过长缺口'); break;
        case 'H':
          mob(5,region>=2?'shield':'hopper'); stack(9,2,2); block(10,5,'power'); mob(14,'hopper');
          if(region>=2)hint(x,'蓝盾会挡住正面火球 · 跳踩或趁转身追击');
          arch(6,5,3); break;
        case 'Z':
          b.rotors.push({x:x+9,y:G+1.05,length:region>=4?5:4,speed:(index%3?-1:1)*(1.55+region*0.12)});
          stack(4,2,1);stack(13,2,1);arch(6,7,4);
          hint(x,'旋转火轮 · 从高处起跳');break;
        case 'X': {
          const upper=(region+b.forks.length)%2===1;
          b.row('hard',x+4,x+13,3);
          b.forks.push({x:x+11,upper});
          hint(x,'选择绿灯通道 · 红灯会送回岔路');break;
        }
        case 'V':
          hazard(5); stack(8,2,2); hazard(13); coins(7,4,4);
          hint(x,'地面闪光后会喷火 · 看准间隔'); break;
        case 'L':
          hole(4,12); pad(5,1,3,'lift',0.8,1.8); stack(10,2,3,-1); hazard(11);
          pad(14,1,2,'fall'); coins(9,4,4); break;
        case 'Q':
          stack(5,2,1);stack(11,2,1);mob(11,'tosser',1);
          arch(5,6,3);hint(x+1,'投手亮起时 · 改变方向避开落点');break;
        case 'I':
          stack(4,3,2);stack(11,3,3);mob(8,'seeker',2,4);
          coins(4,3,3);coins(11,3,4);hint(x+1,'粉色飞行器会追踪 · 从上方踩下');break;
        case 'N':
          stack(5,7,1,1);coins(5,7,0);coins(7,3,3);
          b.hidden.push({x:x+14,y:G+3,content:'1up'});
          hint(x+2,'大形态按住 ↓ 钻过矮洞 · 寻找闪光的暗砖'); break;
        case 'Y':
          b.pipe(x+7,2,true);b.room=room;
          b.portals.push({kind:'in',side:true,x:x+7,y:G,to:room+3});
          coins(3,3,1);coins(10,4,1);hint(x+2,'贴近横管 · 按住 → 进入');break;
        case 'R':
          b.cloud=true; b.room=room;
          b.portals.push({kind:'in',vine:true,x:x+6,y:G,to:room+3});
          coins(10,4,1);hint(x+2,'在藤蔓下按住 ↑ 攀爬 · 左右离开');break;
        case 'U': case 'u': {
          const h = sea ? 2 : 3;
          pipe(5,h); coins(5,2,h+2); b.room = room;
          b.portals.push({x:x+6,y:G+h,to:room+3,kind:'in'});
          b.stairs(x+10,3,-1); if(!sea) mob(14);
          hint(x+2,'站上金环水管 · 按 ↓ 进入密室'); break;
        }
        // Coral gates leave at least four units of vertical clearance.
        case 'w':
          b.flows.push({x:x+4,w:9,vx:region%2?1.35:-1.65,sink:region<3?2:3.2});
          stack(8,2,2);arch(5,8,4);
          hint(x,'气泡标出暗流 · 连续点跳抵抗下沉');break;
        case 'a':
          stack(6,3,3); arch(4,7,4); mob(12,'ray',2,2); break;
        case 'b':
          stack(5,3,5,5); coins(4,6,2); stack(12,2,4); mob(14,'ray',6); break;
        case 'c':
          stack(4,2,5); stack(11,2,5,5); coins(3,4,7); coins(10,4,2);
          mob(9,'jelly',3.6,1.8); break;
        case 'd':
          mob(5,'ray',2.5,3); mob(11,'ray',6,3); arch(6,6,2); block(14,4,'power'); break;
        case 'e':
          stack(4,2,3); stack(4,2,3,7); stack(12,2,4);
          coins(3,5,5); mob(10,'jelly',4,2.6); coins(12,3,7); break;
        case 'f':
          stack(4,3,6,4); stack(10,3,6); mob(9,'ray',4,1.5); coins(4,4,1); coins(10,5,7); break;
        case 'g':
          mob(4,'jelly',4.5,3); mob(9,'jelly',3,2); mob(14,'jelly',5.4,2.5); coins(6,6,7); break;
        case 'h':
          stack(5,3,3); stack(5,3,3,7); mob(10,'ray',4,2.5);
          stack(13,2,4,6); stack(13,2,2); coins(4,4,5); coins(12,4,3); break;
        default: throw Error('Unknown route: '+ch);
      }
      x += span(ch);
    }
    if (b.room) {
      b.ground(room,room+28);
      if(!b.cloud)b.ceil(room,room+28,10);
      if (b.cloud) {
        const stairs=region%2===0?[[4,1],[8,3],[12,5],[16,3]]:[[4,2],[8,4],[12,5],[16,2]];
        for(const [d,h] of stairs){
          b.row('hard',room+d,room+d+2,h);b.coinRow(room+d,room+d+2,h+1);
        }
        b.q(room+13,9,'1up'); b.coinRow(room+7,room+16,0);
      } else if(b.portals[0].side){
        b.row('hard',room+6,room+10,1);
        b.coinRow(room+5,room+11,0);b.coinArc(room+6,7,3);
        b.row('brick',room+13,room+16,4);
        b.q(room+14,4,'1up');b.coinRow(room+13,room+16,5);
      } else if (sea && region>=3) {
        b.stairs(room+5,3,1);b.coinArc(room+5,7,4);
        b.row('hard',room+11,room+14,2);b.q(room+12,6,'1up');
        b.coinRow(room+10,room+17,0);b.coinRow(room+12,room+15,3);
      } else if (index%3===0){
        b.stairs(room+5,4,1); b.coinArc(room+6,8,5);
        b.row('brick',room+11,room+15,3); b.q(room+13,3,'1up'); b.coinRow(room+10,room+18,1);
      } else if(index%3===1) {
        b.row('hard',room+5,room+8,2); b.row('hard',room+13,room+16,2);
        b.coinArc(room+6,10,4); b.coinRow(room+4,room+17,1);
        b.q(room+10,4,'1up'); b.q(room+11,4,'power');
      } else {
        b.coinArc(room+3,6,2); b.coinArc(room+13,6,2);
        b.stairs(room+7,4,1); b.stairs(room+11,4,-1);
        b.q(room+10,7,'1up'); b.coinRow(room+8,room+13,5);
      }
      b.pipe(room+19,2);
      const entrance = b.portals[0];
      b.portals.push({x:room+20,y:G+2,to:entrance.x+(entrance.side?3.5:3),kind:'out'});
      // An optional second exit at the far end of selected vaults.
      if ([2,9,18,24].includes(index)) {
        b.pipe(room+25,3);
        b.portals.push({x:room+26,y:G+3,to:index+2,kind:'skip'});
      }
    }
    if (keep) {
      checkpoint(2); block(4,3,'power');
      b.arena = {left:x+7, right:goal-2, hp:2+Math.floor(region/2), rank:region};
      b.arena.nodes=[{x:goal-4,y:G+3.2+(region%3)*0.42}];
      if(region>=4)b.arena.nodes.push({x:x+9,y:G+4});
      // Keep the ground route open. The upper route changes in each arena.
      switch(region){
        case 1:pad(12,2.65,3,'slide',2.8,1.32);break;
        case 2:pad(8,3,3,'lift',0.85,1.8);pad(19,3,3,'lift',0.85,-1.8);break;
        case 3:pad(10,2.4,3);pad(14,4.45,3);pad(18,2.4,3);break;
        case 4:pad(11,3.7,3,'wheel',1.4,1.15);pad(17,3.7,3,'wheel',1.4,-1.15);break;
        case 5:pad(8,2.4,3,'fall');pad(14,3.2,3,'fall');pad(20,2.4,3,'fall');break;
        case 6:pad(13,2.35,3,'slide',4.4,1.02);pad(15,4.65,3,'slide',4.4,-1.02);break;
        case 7:pad(9,3.25,3,'lift',1,1.9);pad(14,4.4,3,'fall');pad(19,3.7,3,'wheel',1.3,-1.35);break;
      }
      hint(x+3,'踩核心或触碰点亮的晶体');
    } else if (!sea) {
      // Each finish gives a safe low route or a takeoff for a high flag.
      switch((index+region)%6){
        case 0:b.stairs(end+3,5,1);arch(7,6,6);break;
        case 1:pipe(3,2);pipe(8,4);arch(6,6,5);break;
        case 2:stack(2,3,2);pad(7,3.5,4,'lift',1.3,1.4);coins(7,4,6);break;
        case 3:pad(5,0.42,2,'spring');stack(10,2,4);arch(7,6,5);break;
        case 4:stack(3,2,1);stack(6,2,3);stack(9,2,5);coins(9,3,6);break;
        case 5:b.row('brick',end+3,end+6,2);pad(9,4,3,'slide',1.2,1.3);arch(6,6,5);break;
      }
    } else {
      stack(5,2,2+region%3);arch(4,6,5);
      hint(x+8,'沿金币向上游 · 触碰旗杆');
    }
    // Replace three coins on the actual course, never add a second overlapping pickup.
    // Order follows the entrance on the main path, even for a remote bonus room.
    const pick=(target,inside=false)=>{
      let best,cost=Infinity;
      for(const coin of b.items){
        if((coin.x>goal)!==inside||coin.kind!=='coin')continue;
        const distance=Math.abs(coin.x-target)-Math.min(coin.y-G,5)*0.75;
        if(distance<cost){cost=distance;best=coin;}
      }
      best.kind='shard';
      return best;
    };
    const first=pick(index===0?23:end*0.24);
    const middle=b.room?pick(room+12,true):pick(end*0.51);
    const last=pick(end*0.82);
    const along=c=>c.x>goal?b.portals[0].x:c.x;
    [first,middle,last].sort((a,b)=>along(a)-along(b)).forEach((c,i)=>c.slot=i);
    if(index===0)hint(26,'每关有三枚星芒 · 金环水管里也藏着一枚');
    b.flag(goal); b.castle(goal+5);
    return b;
  }
  SM.levels = routes.map((_,i) => () => course(i));
})();
