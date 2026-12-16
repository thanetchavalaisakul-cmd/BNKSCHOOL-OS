/* BNK micro-interactions: presentation only, except session-local shortcuts.
   No authentication, server writes, workflow or signature changes. */
(() => {
  "use strict";
  const app = document.getElementById("app");
  if (!app || !window.MutationObserver) return;
  const key = "bnk:micro:shortcuts:v1";
  const reduced = window.matchMedia("(prefers-reduced-motion: reduce)");
  let favorites = [], loaded = false, currentPanel = null, previousCount = null;
  let pending = false, saving = false, undoVersion = 0, notice = null, wasDashboard = false;
  const messages = { valueMissing:"กรุณากรอกข้อมูล", typeMismatch:"รูปแบบข้อมูลไม่ถูกต้อง", tooShort:"ข้อมูลสั้นเกินไป", rangeUnderflow:"ค่าต่ำกว่าที่กำหนด", rangeOverflow:"ค่าสูงกว่าที่กำหนด", stepMismatch:"ค่าไม่ตรงกับช่วงที่กำหนด", patternMismatch:"รูปแบบข้อมูลไม่ถูกต้อง" };
  let counter = 0;
  function el(tag, cls, text) {
    const node = document.createElement(tag);
    if (cls) node.className = cls;
    if (text != null) node.textContent = text;
    return node;
  }
  function button(label, fn, cls="btn btn-ghost") {
    const b = el("button", cls, label); b.type = "button"; b.addEventListener("click", fn); return b;
  }
  function announce(text, action) {
    notice?.remove();
    const host = document.getElementById("toast-root") || document.body;
    const n = el("div","bnk-mi-toast"); n.setAttribute("role","status");
    n.append(el("span","",text));
    if (action) n.append(button("ย้อนกลับ",()=>{n.remove(); action();}));
    host.append(n); notice = n;
    setTimeout(()=>{n.remove(); if(notice===n)notice=null;},8000);
  }
  function reset() {
    loaded=false; favorites=[]; previousCount=null; currentPanel=null; undoVersion++;
    notice?.remove(); notice=null;
    try { sessionStorage.removeItem(key); } catch {}
  }
  function getFavorites() {
    if (!loaded) {
      loaded=true;
      try { const parsed=JSON.parse(sessionStorage.getItem(key)||"[]");
        favorites=Array.isArray(parsed)?[...new Set(parsed.filter(x=>typeof x==="string"&&/^module:[a-z0-9_]+$/.test(x)))].slice(0,12):[];
      } catch { favorites=[]; }
    }
    return favorites;
  }
  function navItems() {
    const items=new Map();
    for(const b of app.querySelectorAll(".sidebar [data-view]")) {
      const id=b.dataset.view;
      if(!/^module:[a-z0-9_]+$/.test(id||"")||b.disabled||b.closest("[hidden],.hidden")) continue;
      const label=(b.querySelector(".nav-label")?.textContent||b.textContent||"").trim().replace(/\s+/g," ").slice(0,100);
      if(label&&!items.has(id))items.set(id,{label,b});
    }
    return items;
  }
  function changeFavorites(next, message, canUndo=false) {
    if(saving||!wasDashboard)return;
    const before=[...getFavorites()]; const version=++undoVersion;
    saving=true; favorites=[...next]; paintPanel(); // Optimistic UI; local persistence only.
    Promise.resolve().then(()=>{
      if(version!==undoVersion||!wasDashboard)return;
      sessionStorage.setItem(key,JSON.stringify(next));
      announce(message,canUndo?()=>{if(version===undoVersion&&wasDashboard)changeFavorites(before,"คืนรายการโปรดแล้ว");}:null);
    }).catch(()=>{
      if(version!==undoVersion)return;
      favorites=before; paintPanel(); announce("บันทึกรายการโปรดไม่สำเร็จ คืนค่าเดิมแล้ว");
    }).finally(()=>{saving=false;paintPanel();});
  }
  async function copyLabel(value) {
    try { await navigator.clipboard.writeText(value); announce("คัดลอกชื่อระบบแล้ว"); }
    catch { announce("คัดลอกไม่สำเร็จ กรุณาเลือกข้อความแล้วคัดลอกด้วยตนเอง"); }
  }
  function holdButton() {
    let start=0, completed=false;
    const b=button("กดค้างเพื่อล้างรายการโปรด",e=>{
      if(e.detail===0){ if(window.confirm("ล้างรายการโปรดในแท็บนี้หรือไม่?"))changeFavorites([],"ล้างรายการโปรดแล้ว",true); }
      else if(completed)changeFavorites([],"ล้างรายการโปรดแล้ว",true);
      else announce("กดค้างประมาณ 1.2 วินาทีเพื่อยืนยัน");
      completed=false;
    });
    b.classList.add("bnk-mi-hold");
    b.addEventListener("pointerdown",e=>{if(e.button!==0)return;start=performance.now();completed=false;b.classList.add("bnk-mi-holding");});
    b.addEventListener("pointerup",()=>{completed=!!start&&performance.now()-start>=1200;start=0;b.classList.remove("bnk-mi-holding");});
    for(const event of ["pointercancel","pointerleave","blur"])b.addEventListener(event,()=>{start=0;completed=false;b.classList.remove("bnk-mi-holding");});
    return b;
  }
  function dashboardSafe() {
    return !!app.querySelector(".home-dashboard-v2")&&!document.querySelector(".modal-backdrop:not(.hidden),[role=dialog]:not(.hidden),.bnk-welcome-overlay")&&!app.querySelector(".sidebar-open");
  }
  function refresh() { if(dashboardSafe())location.reload();else announce("ปิดหน้าต่างที่เปิดอยู่ก่อนรีเฟรช"); }
  function paintPanel() {
    const panel=currentPanel;
    if(!panel?.isConnected)return;
    const items=navItems(), selected=getFavorites().filter(id=>items.has(id));
    const previousSelection=panel.querySelector("select")?.value;
    const active=document.activeElement;
    // Keep keyboard focus when possible on a control replaced by our own render.
    const focusKey=panel.contains(active)?active?.dataset?.miFocus:null;
    panel.replaceChildren();
    const head=el("div","bnk-mi-head");head.append(el("h3","","รายการโปรดของฉัน"),button("↻ รีเฟรช Dashboard",refresh));
    panel.append(head,el("p","bnk-mi-help","ทางลัดส่วนตัวในแท็บนี้ ไม่ได้เปลี่ยนข้อมูลหรือสิทธิ์ในระบบกลาง"));
    const add=el("div","bnk-mi-add"), sel=el("select","select");
    sel.setAttribute("aria-label","เลือกระบบที่ต้องการเพิ่ม");sel.dataset.miFocus="select";
    const empty=el("option","","เลือกระบบ");empty.value="";sel.append(empty);
    for(const [id,item] of items){if(!selected.includes(id)){const o=el("option","",item.label);o.value=id;sel.append(o);}}
    if(previousSelection&&[...sel.options].some(o=>o.value===previousSelection))sel.value=previousSelection;
    const addBtn=button("+ เพิ่มทางลัด",()=>{if(sel.value&&items.has(sel.value)&&!selected.includes(sel.value)&&selected.length<12)changeFavorites([...selected,sel.value],"เพิ่มรายการโปรดแล้ว",true);});
    addBtn.dataset.miFocus="add";addBtn.disabled=saving||selected.length>=12;
    add.append(sel,addBtn);panel.append(add);
    const list=el("div","bnk-mi-list");
    for(const id of selected) {
      const item=items.get(id), row=el("div","bnk-mi-row"), actions=el("div","bnk-mi-actions");
      const open=button(item.label,()=>{const target=navItems().get(id)?.b;if(target&&!target.disabled)target.click();},"bnk-mi-open");
      open.dataset.miFocus="open-"+id;
      const more=button("⋯",()=>{const next=actions.hidden;actions.hidden=!next;more.setAttribute("aria-expanded",String(next));});
      more.setAttribute("aria-label","คำสั่งสำหรับ "+item.label);more.setAttribute("aria-expanded","false");more.dataset.miFocus="more-"+id;
      actions.hidden=true;
      const copy=button("คัดลอกชื่อ",()=>copyLabel(item.label));
      const remove=button("นำออก",()=>changeFavorites(selected.filter(x=>x!==id),"นำออกจากรายการโปรดแล้ว",true));remove.disabled=saving;
      actions.append(copy,remove);row.append(open,more,actions);
      let touch=null;
      row.addEventListener("pointerdown",e=>{if(e.pointerType==="touch")touch={x:e.clientX,y:e.clientY};});
      row.addEventListener("pointerup",e=>{if(touch&&touch.x-e.clientX>55&&Math.abs(e.clientY-touch.y)<35){actions.hidden=false;more.setAttribute("aria-expanded","true");}touch=null;});
      row.addEventListener("pointercancel",()=>{touch=null;});
      list.append(row);
    }
    if(!selected.length)list.append(el("p","bnk-mi-help","ยังไม่มีรายการโปรด"));
    panel.append(list);if(selected.length&&!saving)panel.append(holdButton());
    if(focusKey)Array.from(panel.querySelectorAll("[data-mi-focus]")).find(x=>x.dataset.miFocus===focusKey)?.focus();
  }
  function describe(input,node) {
    if(!node.id)node.id="bnk-mi-hint-"+(++counter);
    const ids=(input.getAttribute("aria-describedby")||"").split(/\s+/).filter(Boolean);
    if(!ids.includes(node.id))input.setAttribute("aria-describedby",[...ids,node.id].join(" "));
  }
  const validationHints=new WeakMap(), passwordHints=new WeakMap();
  function validate(input) {
    if(!input.matches('input[type="email"]')||input.disabled||input.readOnly)return;
    let hint=validationHints.get(input);
    if(!hint){hint=el("span","bnk-mi-validation");hint.setAttribute("aria-live","polite");input.after(hint);describe(input,hint);validationHints.set(input,hint);}
    const invalid=!input.validity.valid&&(input.value!==""||input.required);
    hint.classList.toggle("bnk-mi-invalid",invalid);
    hint.textContent=invalid?(Object.keys(messages).find(k=>input.validity[k])?messages[Object.keys(messages).find(k=>input.validity[k])]:input.validationMessage):(input.value?"รูปแบบอีเมลถูกต้อง":"");
  }
  function strength(input) {
    if(!input.matches('input[type="password"][autocomplete="new-password"]'))return;
    let hint=passwordHints.get(input);
    if(!hint){hint=el("div","bnk-mi-strength");const meter=el("meter","");meter.min=0;meter.max=4;meter.setAttribute("aria-label","ความแข็งแรงของรหัสผ่านโดยประมาณ");hint.append(meter,el("span",""));input.after(hint);describe(input,hint);passwordHints.set(input,hint);}
    const value=input.value, score=value?Math.min(4,(value.length>=8?1:0)+(value.length>=12?1:0)+(value.length>=16?1:0)+(/[a-z]/i.test(value)&&/[^a-z]/i.test(value)&&value.length>=12?1:0)):0;
    hint.firstChild.value=score;hint.lastChild.textContent=value?["อ่อนมาก","อ่อน","ปานกลาง","ค่อนข้างแข็งแรง","แข็งแรงโดยประมาณ"][score]:"ใช้รหัสผ่านที่ยาวและไม่ซ้ำกับระบบอื่น";
  }
  function stepper(input) {
    if(input.dataset.miStepper||input.disabled||input.readOnly||input.step==="any"||!input.closest(".field"))return;
    input.dataset.miStepper="1";
    const controls=el("span","bnk-mi-stepper");
    const label=input.labels?.[0]?.textContent||input.closest(".field")?.querySelector("label")?.textContent||"จำนวน";
    for(const [delta,txt] of [[-1,"−"],[1,"+"]]){
      const b=button(txt,()=>{if(input.disabled||input.readOnly)return;try{const before=input.value;if(delta<0)input.stepDown();else input.stepUp();if(before!==input.value){input.dispatchEvent(new Event("input",{bubbles:true}));input.dispatchEvent(new Event("change",{bubbles:true}));}}catch{}});b.setAttribute("aria-label",(delta<0?"ลด ":"เพิ่ม ")+label.trim());controls.append(b);
    }
    input.after(controls);
  }
  function sync() {
    pending=false;
    const dash=!!app.querySelector(".dashboard");
    if(!dash&&wasDashboard)reset();
    wasDashboard=dash;
    document.querySelectorAll('input[type="password"][autocomplete="new-password"]').forEach(strength);
    // Explicitly allow only existing bounded year/quantity controls, never money or score fields.
    document.querySelectorAll("#setting-current-academic-year,#setting-assistant-years,#setting-standard-years,#setting-special-years,#school-period-count,#period-count").forEach(stepper);
    document.querySelectorAll("button[data-old-text]").forEach(b=>{
      b.classList.toggle("bnk-mi-loading",b.disabled&&/^กำลัง/.test(b.textContent.trim()));
    });
    const badge=app.querySelector("#notification-btn .badge"), count=badge?Number(badge.textContent.trim()):0;
    if(dash&&Number.isFinite(count)){
      if(badge&&previousCount!==null&&count>previousCount&&!reduced.matches){badge.classList.add("bnk-mi-bump");badge.addEventListener("animationend",()=>badge.classList.remove("bnk-mi-bump"),{once:true});}
      previousCount=count;
    }
    const home=app.querySelector(".home-dashboard-v2");
    if(home&&!home.querySelector(".bnk-mi-panel")) {
      currentPanel=el("section","panel bnk-mi-panel");home.append(currentPanel);paintPanel();
    }
  }
  function schedule(){if(!pending){pending=true;requestAnimationFrame(sync);}}
  document.addEventListener("input",e=>{if(e.target instanceof HTMLInputElement){validate(e.target);strength(e.target);}});
  document.addEventListener("focusout",e=>{if(e.target instanceof HTMLInputElement)validate(e.target);});
  document.addEventListener("click",e=>{if(e.target.closest?.("#signout-btn,#pending-signout"))reset();},true);
  let pull=null;
  document.addEventListener("touchstart",e=>{const t=e.touches[0];pull=e.touches.length===1&&dashboardSafe()&&window.scrollY<=0&&!e.target.closest("button,a,input,select,textarea,.bnk-mi-row")?{x:t.clientX,y:t.clientY}:null;},{passive:true});
  document.addEventListener("touchend",e=>{const t=e.changedTouches[0];if(pull&&t&&t.clientY-pull.y>115&&Math.abs(t.clientX-pull.x)<45&&window.scrollY<=0&&dashboardSafe())refresh();pull=null;},{passive:true});
  document.addEventListener("touchcancel",()=>{pull=null;},{passive:true});
  new MutationObserver(records=>{
    if(records.some(r=>!r.target.closest?.(".bnk-mi-panel,.bnk-mi-strength,.bnk-mi-validation,.bnk-mi-stepper,.bnk-mi-toast")))schedule();
  }).observe(document.body,{childList:true,subtree:true,attributes:true,attributeFilter:["disabled"],characterData:true});
  schedule();
})();
