// SPDX-License-Identifier: AGPL-3.0-or-later
// YinDuo bridge: 浏览器登录页。电脑浏览器打开手机上显示的地址（http://<ip>:<port>/），
// 页面自己调同一台手机的 /api/info、/api/qr、/api/qr/poll、/api/qishui/sms/*，出各家二维码，用官方 App 扫。
// 纯静态 HTML + 原生 JS，不引外部资源（电脑没外网也能用）；二维码图由手机用 CoreImage 生成（/api/qr.png）。
import Foundation

public enum YDLanWebPage {
    public static let html: String = #"""
<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>音多 · 浏览器登录</title>
<style>
:root{--bg:#09101a;--card:rgba(255,255,255,.06);--line:rgba(255,255,255,.1);--txt:#eef3f8;--sub:rgba(238,243,248,.6);--acc:#3fd6e6}
*{box-sizing:border-box}body{margin:0;background:radial-gradient(1200px 600px at 20% -10%,#123048 0,transparent 60%),var(--bg);color:var(--txt);
font:15px/1.5 -apple-system,BlinkMacSystemFont,"PingFang SC","Microsoft YaHei",sans-serif;min-height:100vh}
.wrap{max-width:980px;margin:0 auto;padding:36px 20px 60px}
h1{font-size:28px;margin:0 0 6px;letter-spacing:.5px}h1 b{color:var(--acc)}
.lead{color:var(--sub);margin:0 0 26px}
.dev{display:inline-flex;align-items:center;gap:8px;padding:6px 12px;border-radius:999px;background:var(--card);border:1px solid var(--line);font-size:13px;color:var(--sub);margin-bottom:22px}
.dot{width:8px;height:8px;border-radius:50%;background:#2ecc71}.dot.off{background:#e67e22}
.grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(280px,1fr));gap:16px}
.card{background:var(--card);border:1px solid var(--line);border-radius:20px;padding:18px;display:flex;flex-direction:column;gap:12px}
.head{display:flex;align-items:center;gap:10px}.brand{width:12px;height:12px;border-radius:50%}
.name{font-weight:700;font-size:17px;flex:1}.st{font-size:13px;color:var(--sub)}.st.ok{color:#2ecc71;font-weight:600}.st.scan{color:#f1c40f;font-weight:600}
.qr{background:#fff;border-radius:14px;padding:12px;display:none;align-self:center}.qr img{display:block;width:200px;height:200px;image-rendering:pixelated}
.tip{font-size:12px;color:var(--sub);text-align:center;display:none}
button{appearance:none;border:0;border-radius:12px;padding:10px 14px;font-weight:600;font-size:14px;cursor:pointer;background:var(--acc);color:#04222a}
button.ghost{background:rgba(255,255,255,.1);color:var(--txt)}button:disabled{opacity:.5;cursor:default}
.row{display:flex;gap:8px;flex-wrap:wrap}.row input{flex:1;min-width:0;background:rgba(0,0,0,.3);border:1px solid var(--line);border-radius:10px;color:var(--txt);padding:9px 10px;font-size:14px}
.err{font-size:12px;color:#ff8a7a;display:none}
.foot{margin-top:28px;color:var(--sub);font-size:12px}
</style>
</head>
<body>
<div class="wrap">
<h1><b>音多</b> · 浏览器登录</h1>
<p class="lead">点平台出二维码，用那家官方 App 扫一扫；登录结果直接存进手机上的音多。</p>
<div class="dev"><span class="dot" id="dot"></span><span id="dev">正在连接手机…</span></div>
<div class="grid" id="grid"></div>
<p class="foot">登录凭证只保存在手机上，本页只拿到二维码和登录状态。手机上离开「浏览器登录」页或 10 分钟后自动关闭。</p>
</div>
<script>
const COLORS={qishui:"#18c2a5",netease:"#e60026",qq:"#31c27c",kugou:"#2ca2f9",bodian:"#ff9f1a"};
const APPS={qishui:"汽水音乐",netease:"网易云音乐",qq:"QQ / 微信",kugou:"酷狗音乐",bodian:"波点音乐"};
const st={};
const $=s=>document.querySelector(s);
async function api(path,body){
  const o=body?{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify(body)}:{};
  const r=await fetch(path,o);return r.json();
}
function card(p){
  const qqCh=p.id==="qq"?`<div class="row"><button class="ghost" data-ch="qq">QQ 扫</button><button class="ghost" data-ch="wechat">微信扫</button><button class="ghost" data-ch="qqmusic">QQ音乐扫</button></div>`:"";
  const sms=p.id==="qishui"?`<div class="row sms"><input placeholder="手机号" inputmode="numeric" class="ph"><button class="ghost sendc">发验证码</button></div>
  <div class="row sms"><input placeholder="验证码" inputmode="numeric" class="cd"><button class="ghost dosms">短信登录</button></div>`:"";
  return `<div class="card" id="c-${p.id}"><div class="head"><span class="brand" style="background:${COLORS[p.id]||"#888"}"></span>
  <span class="name">${p.name}</span><span class="st" id="s-${p.id}"></span></div>
  ${p.id==="qq"?qqCh:`<button class="go" data-p="${p.id}">出二维码</button>`}
  <div class="qr" id="q-${p.id}"><img alt=""></div><div class="tip" id="t-${p.id}">打开${APPS[p.id]||p.name} App 扫一扫</div>
  ${sms}<div class="err" id="e-${p.id}"></div></div>`;
}
function setStatus(p){
  const el=$("#s-"+p.id);if(!el)return;
  if(p.loggedIn){el.className="st ok";el.textContent="✓ "+(p.nickname||"已登录");$("#q-"+p.id).style.display="none";$("#t-"+p.id).style.display="none";}
  else if(!st[p.id]){el.className="st";el.textContent="未登录";}
}
function err(id,m){const e=$("#e-"+id);e.textContent=m||"";e.style.display=m?"block":"none";}
async function makeQR(id,channel){
  err(id,"");clearTimeout(st[id]&&st[id].timer);
  const s=$("#s-"+id);s.className="st";s.textContent="正在出码…";
  try{
    const r=await api("/api/qr",channel?{platform:id,channel}:{platform:id});
    if(r.ok===false){s.textContent="";err(id,r.message||"出码失败");return;}
    const img=$("#q-"+id+" img");
    img.src=r.image?("data:image/png;base64,"+r.image):("/api/qr.png?text="+encodeURIComponent(r.payload||""));
    $("#q-"+id).style.display="block";$("#t-"+id).style.display="block";
    s.textContent="等待扫码";st[id]={token:r.token};poll(id);
  }catch(e){s.textContent="";err(id,"连不上手机，确认手机上的「浏览器登录」页还开着");}
}
async function poll(id){
  const cur=st[id];if(!cur)return;
  try{
    const r=await api(`/api/qr/poll?platform=${id}&token=${encodeURIComponent(cur.token)}`);
    const s=$("#s-"+id);
    if(r.state==="loggedIn"){delete st[id];s.className="st ok";s.textContent="✓ "+(r.nickname||"已登录");$("#q-"+id).style.display="none";$("#t-"+id).style.display="none";return;}
    if(r.state==="scanned"){s.className="st scan";s.textContent="已扫码，请在手机上确认";}
    if(r.state==="expired"||r.state==="error"){delete st[id];s.className="st";s.textContent="";$("#q-"+id).style.display="none";$("#t-"+id).style.display="none";err(id,r.message||"二维码失效了，重新出码");return;}
  }catch(e){}
  cur.timer=setTimeout(()=>poll(id),2000);
}
async function refresh(){
  try{
    const i=await api("/api/info");
    $("#dot").className="dot";$("#dev").textContent="已连上 "+i.device+" · 音多 build "+i.build;
    if(!$("#grid").children.length){$("#grid").innerHTML=i.platforms.map(card).join("");bind();}
    i.platforms.forEach(setStatus);
  }catch(e){$("#dot").className="dot off";$("#dev").textContent="手机上的服务已关闭，回到手机重新打开「浏览器登录」";}
}
function bind(){
  document.querySelectorAll(".go").forEach(b=>b.onclick=()=>makeQR(b.dataset.p));
  document.querySelectorAll("[data-ch]").forEach(b=>b.onclick=()=>makeQR("qq",b.dataset.ch));
  const c=$("#c-qishui");if(!c)return;
  c.querySelector(".sendc").onclick=async()=>{err("qishui","");
    const r=await api("/api/qishui/sms/send",{phone:c.querySelector(".ph").value.trim()});
    if(r.ok===false)err("qishui",r.message||"发送失败");else $("#s-qishui").textContent="验证码已发送";};
  c.querySelector(".dosms").onclick=async()=>{err("qishui","");
    const r=await api("/api/qishui/sms/login",{phone:c.querySelector(".ph").value.trim(),code:c.querySelector(".cd").value.trim()});
    if(r.state==="loggedIn"){$("#s-qishui").className="st ok";$("#s-qishui").textContent="✓ "+(r.nickname||"已登录");}else err("qishui",r.message||"登录失败");};
}
refresh();setInterval(refresh,5000);
</script>
</body>
</html>
"""#
}
