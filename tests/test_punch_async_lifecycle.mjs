import assert from "node:assert/strict";
import test from "node:test";
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { spawnSync } from "node:child_process";
import { runInNewContext } from "node:vm";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const source = process.env.TIMECARD_TEST_SOURCE || join(root, "scripts", "punch_104_chrome.sh");

test("正式月曆探針讀取分開的上班與下班面板", () => {
  const panels = ["09:25", "18:03"].map((time) => ({ getAttribute: () => time, innerText: time }));
  const row = {
    innerText: "今天 09:25 18:03",
    getBoundingClientRect: () => ({ width: 100, height: 100 }),
    querySelectorAll: () => panels,
  };
  const payload = readFileSync(source, "utf8").split("calendar_payload='", 2)[1]?.split("\n'\n\nJS_FILE=", 1)[0];
  assert.ok(payload);
  const result = JSON.parse(runInNewContext(payload, {
    document: { querySelectorAll: (selector) => selector === ".date.today" ? [row] : [] },
    getComputedStyle: () => ({ display: "block", visibility: "visible" }),
  }));
  assert.deepEqual(result.todayTimes, ["09:25", "18:03"]);
  assert.equal(result.history, null, "月曆摘要不得充當完整歷程");
});

// 執行正式 shell 與其中的 JS；僅以隔離 DOM／虛擬時間取代 Chrome 和 sleep。
const driver = String.raw`
const fs = require("node:fs");
const vm = require("node:vm");
const path = require("node:path");
const statePath = process.env.FAKE_BROWSER_STATE;
const s = JSON.parse(fs.readFileSync(statePath, "utf8"));
const argv = process.argv.slice(2).join("\n");
const save = () => fs.writeFileSync(statePath, JSON.stringify(s));
if (path.basename(process.argv[1]) === "sleep") {
  s.elapsed += Number(process.argv[2]);
  s.clockElapsed = (s.clockElapsed || 0) + Number(process.argv[2]);
  save();
  if (s.terminateAfterClick && s.clicks && !s.terminationSent) {
    s.terminationSent=true; save(); process.kill(process.ppid,"SIGTERM");
  }
  process.exit(0);
}
if (argv.includes("set homeIDs to {}")) {
  s.resolutions=(s.resolutions||0)+1; save();
  if (s.missingHome || s.ambiguousHome) process.exit(1);
  process.stdout.write("12345\n"); process.exit(0);
}
const jsPath = argv.match(/read POSIX file "([^"]+)"/)?.[1];
if (!jsPath) throw new Error("非預期的 AppleScript 呼叫");
// AppleScript 未指定 class utf8 時以 MacRoman 解碼；不得讓 fixture 偷補 UTF-8。
const script = new TextDecoder(argv.includes('as «class utf8»') ? 'utf-8' : 'macintosh').decode(fs.readFileSync(jsPath));
if (!argv.includes('if (id of t as text) is "12345" and (')) throw new Error("未鎖定首頁分頁 ID");
if (argv.includes('set active tab index of w to tabIndex')) throw new Error("不得使用等待前的分頁位置切換焦點");
if (argv.includes('tabUrl starts with "https://pro.104.com.tw/"')) throw new Error("不得使用網域前綴選取");
if (s.tabGone && jsPath.includes("timecard_104_js")) { save(); process.exit(1); }
const inspection = jsPath.includes("inspect_104_dom");
if (inspection) s.freshReads=(s.freshReads || 0)+1;
const kind = jsPath.includes("calendar") || inspection ? "calendar" : jsPath.includes("confirm") ? "confirm" : "punch";
const busy = () => s.clicks > 0 && s.elapsed < s.latency && !s.aborted;
const done = () => s.clicks > 0 && s.elapsed >= s.latency && !s.aborted;
if (kind === "calendar" && argv.includes('if "true" = "true" then')) {
  if (s.clicks) {
    s.reloadsAfterClick++;
    if (busy()) { s.pendingReloads++; s.aborted = true; }
  } else s.reloadsBeforeClick++;
  if (s.detailLostOnReload) s.detailOpen=false;
}
if (kind === "confirm" && s.probeError) {
  save();
  process.stderr.write("確認探針失去連線\n");
  process.exit(1);
}
const rect = () => ({width:100,height:30,x:0,y:0,left:0,top:0});
const makeElement = (text) => ({
  innerText:text,textContent:text,className:"btn",tagName:"SPAN",
  getBoundingClientRect:rect, getAttribute:()=>text,
  scrollIntoView(){}, closest(){return this;},
});
const punch = makeElement("打卡");
punch.click = () => {
  s.clicks++; s.elapsed=0;
  if (s.recoverAfterFirst) {
    // 故障等待後的伺服器新增時間必須依當次點擊時計算，不能仍用等待前的固定09:32:05。
    s.newTime=new Date(now + 8*3600000 + s.latency*1000).toISOString().slice(11,19);
  }
};
const confirm = makeElement("確定");
confirm.click = () => {s.confirmClicks++; s.confirmed=true;};
const widget = makeElement(busy() ? "打卡中..." : "打卡");
if (s.widgetHidden && !done()) widget.getBoundingClientRect = () => ({width:0,height:0});
const oldTimes = s.emptyBaseline && s.elapsed < (s.oldRecordDelay ?? Infinity) ? [] : ["09:25"];
const panelTimes = s.calendarTimes || (done() && !s.reject && (!s.requireReload || s.reloadsAfterClick) ? [...oldTimes,"09:32"] : oldTimes);
const row = makeElement("13 " + panelTimes.join(" "));
row.querySelectorAll = () => panelTimes.length ? panelTimes.map(makeElement) : s.abnormalPanel ? [makeElement("未比對")] : [];
const dateButton = makeElement(s.staleToday && !s.reloadsBeforeClick ? "14" : "13");
dateButton.click = () => {s.detailOpens=(s.detailOpens || 0)+1; if (!s.detailCannotOpen) s.detailOpen=true;};
row.querySelector = selector => selector === ".date-panel-text" ? dateButton : null;
const view = makeElement("今日明細");
const viewDate = makeElement(s.detailDate || "2026.10.13 星期二");
const recorded = done() && !s.reject && (!s.requireReload || s.reloadsAfterClick) && (!s.requireFresh || s.freshReads);
const beforeTimes = s.beforeTimes || oldTimes.map(time => time + ":00");
const newTime = s.newTime || "09:32:05";
const historyTimes = recorded ? (s.afterTimes || [...beforeTimes, newTime]) : beforeTimes;
const loadingDetail = (s.clockElapsed || 0) < (s.detailLoadingUntil || 0);
const section = makeElement(beforeTimes.length || recorded ? historyTimes.join(" ") : s.noEmptyMessage ? "上班 未打卡 下班 未打卡" : "本日無打卡資料" + (s.contradictoryTime ? " 09:25:00" : ""));
const event = s.slotEvent || s.event || "arrive";
const arriveTime = recorded && (event === "arrive" || event === "both") && !s.keepFirstArrive ? newTime : beforeTimes[0] || "未打卡";
const leaveTime = recorded && (event === "leave" || event === "both" || s.keepFirstArrive) ? newTime : s.beforeLeave || "未打卡";
// 真實頁面載入中顯示 - -；另保留欄位尚未掛載的負向案例。
section.querySelector = (selector) => loadingDetail && s.missingLoadingSlots ? null : selector === ".clockIn .time" ? makeElement(loadingDetail ? "- -" : arriveTime) : selector === ".clockOut .time" ? makeElement(loadingDetail ? "- -" : leaveTime) : null;
section.querySelectorAll = (selector) => selector === ".timeList .timeItem" && !loadingDetail ? historyTimes.map(time => {
  const item = makeElement(time);
  item.querySelector = () => makeElement(time);
  return item;
}) : [];
view.querySelector = (selector) => selector === ".viewDate" ? viewDate : selector === ".clockInSection" ? section : null;
for (const [key, el] of [["view",view],["date",viewDate],["section",section]]) {
  if (s.hiddenDetail === key) el.getBoundingClientRect = () => ({width:0,height:0});
}
const dialog = makeElement(s.genericDialog ? "處理提示 確定" : "打卡成功！確定");
dialog.querySelectorAll = () => [confirm];
const hasConfirm = done() && s.hasDialog && !s.confirmed;
const document = {
  title:"隔離 104 fixture",
  body:{innerText:"隔離 104 fixture"},
  querySelectorAll(selector) {
    if (selector.includes(".date.today")) return [row];
    if (selector === ".dailyView") return s.noDetail || ((s.detailInitiallyClosed || (s.detailLostOnReload && s.reloadsAfterClick)) && !s.detailOpen) || (!beforeTimes.length && !s.emptyProof) ? [] : [view];
    if (selector.includes(".PSC-ClockIn")) return s.widgetMissing && !done() ? [] : [widget];
    if (selector.includes("dialog") || selector.includes(".modal")) return hasConfirm ? [dialog] : [];
    return kind === "punch" ? [punch] : hasConfirm || s.unrelatedConfirm ? [confirm] : [];
  }
};
const getComputedStyle = () => ({display:"block",visibility:"visible"});
const window = {getComputedStyle,outerWidth:1200,innerWidth:1200,outerHeight:900,innerHeight:800,screenX:0,screenY:0};
const location = {hostname:"pro.104.com.tw",pathname:s.wrongPage ? "/psc2/m1/f01101" : "/psc2",href:s.wrongPage ? "https://pro.104.com.tw/psc2/m1/f01101" : "https://pro.104.com.tw/psc2"};
// 虛擬 Date 同時約束正式 click 與 DOM 觀測，與上游 TIMECARD_TIMESTAMP 無關。
const now = Date.parse(s.clockBase || "2026-10-13T01:32:00Z") + (s.clockElapsed || 0) * 1000;
class MockDate extends Date { constructor(...args) { super(...(args.length ? args : [now])); } }
let output = vm.runInNewContext(script,{document,window,location,getComputedStyle,Date:MockDate});
if (kind === "punch" && s.ambiguousClicked) output=JSON.stringify({clicked:"false",reason:"ambiguous"});
save();
process.stdout.write(String(output)+"\n");
`;

function runCase(options = {}) {
  const temp = mkdtempSync(join(tmpdir(), "104-async-test-"));
  try {
    for (const dir of ["scripts", "config", "bin", "tmp"]) mkdirSync(join(temp, dir));
    copyFileSync(source, join(temp, "scripts", "punch_104_chrome.sh"));
    copyFileSync(join(root, "scripts", "is_skip_date.sh"), join(temp, "scripts", "is_skip_date.sh"));
    copyFileSync(join(root, "scripts", "inspect_104_dom.sh"), join(temp, "scripts", "inspect_104_dom.sh"));
    for (const name of ["timecard_block.py", "104_home.applescript"]) {
      copyFileSync(join(root, "scripts", name), join(temp, "scripts", name));
    }
    for (const name of ["prepare_chrome_for_timecard.sh", "report_timecard_status.sh"]) {
      writeFileSync(join(temp, "scripts", name), "#!/bin/bash\nexit 0\n");
    }
    const reportCapture=join(temp,"notifications.txt");
    writeFileSync(reportCapture,"");
    writeFileSync(join(temp,"scripts","report_timecard_status.sh"),'#!/bin/bash\nprintf "notify\\n" >> "$REPORT_CAPTURE"\n');
    if (options.prepareSeconds) writeFileSync(join(temp, "scripts", "prepare_chrome_for_timecard.sh"), "#!/bin/bash\nsleep " + options.prepareSeconds + "\n");
    writeFileSync(join(temp, "config", "skip_dates.txt"), "");
    const statePath = join(temp, "browser.json");
    writeFileSync(statePath, JSON.stringify({
      elapsed:0, clicks:0, aborted:false, pendingReloads:0,
      reloadsBeforeClick:0,reloadsAfterClick:0, confirmClicks:0,
      confirmed:false, latency:5, hasDialog:true, ...options,
    }));
    for (const name of ["osascript", "sleep"]) {
      writeFileSync(join(temp, "bin", name), "#!"+process.execPath+"\n"+driver, {mode:0o700});
    }
    const env = {...process.env, PATH:join(temp,"bin")+":/usr/bin:/bin",
      REPORT_CAPTURE:reportCapture, TIMECARD_AUTOMATIC:options.automatic ? "true" : "false",
      TIMECARD_NOTIFY_ENABLED:options.quiet ? "false" : "true",
      TIMECARD_EXISTING_ONLY:options.existingOnly ? "true" : "false",
      FAKE_BROWSER_STATE:statePath, TIMECARD_EVENT:options.event || "arrive",TODAY:"2026-10-13",
      TMPDIR:join(temp,"tmp"),TIMECARD_TIMESTAMP:options.timestamp || "2026-10-12T23:00:00Z",
      TIMECARD_CALENDAR_POLL_ATTEMPTS:"20",TIMECARD_CALENDAR_POLL_INTERVAL_SECONDS:"1"};
    delete env.TIMECARD_STATE_PATH;
    delete env.TIMECARD_LOG_DIR;
    if (options.initialState) {
      mkdirSync(join(temp, "logs"));
      writeFileSync(join(temp, "logs", "presence_state.json"), JSON.stringify({date:"2026-10-13",didArrive:false,didLeave:false,...options.initialState}));
    }
    const proc = spawnSync("/bin/bash", [join(temp, "scripts", "punch_104_chrome.sh")],
      {env,encoding:"utf8",timeout:30000,maxBuffer:1024*1024});
    assert.ifError(proc.error);
    const browser = JSON.parse(readFileSync(statePath,"utf8"));
    const record = JSON.parse(readFileSync(join(temp,"logs","104_punch.jsonl"),"utf8").trim().split("\n").at(-1));
    let nativeState={};
    try { nativeState=JSON.parse(readFileSync(join(temp,"logs","presence_state.json"),"utf8")); } catch (e) { if (e.code!=="ENOENT") throw e; }
    let retryExit=null,retryClicks=null,retryRecord=null;
    if (options.retryAfterAbort || options.repeatAfterSuccess) {
      const retry=spawnSync("/bin/bash",[join(temp,"scripts","punch_104_chrome.sh")],{env,encoding:"utf8",timeout:30000});
      assert.ifError(retry.error); retryExit=retry.status;
      retryClicks=JSON.parse(readFileSync(statePath,"utf8")).clicks;
      retryRecord=JSON.parse(readFileSync(join(temp,"logs","104_punch.jsonl"),"utf8").trim().split("\n").at(-1));
    }
    const preClickRuns=[];
    for (let i=1; i<(options.preClickAttempts || 1); i++) {
      if (options.recoverAfterFirst) {
        const state=JSON.parse(readFileSync(statePath,"utf8"));
        state.noDetail=false;
        writeFileSync(statePath,JSON.stringify(state));
      }
      const retry=spawnSync("/bin/bash",[join(temp,"scripts","punch_104_chrome.sh")],{env,encoding:"utf8",timeout:30000});
      assert.ifError(retry.error);
      preClickRuns.push({exit:retry.status,browser:JSON.parse(readFileSync(statePath,"utf8")),state:JSON.parse(readFileSync(join(temp,"logs","presence_state.json"),"utf8"))});
    }
    return {exit:proc.status,browser,record,stderr:proc.stderr,nativeState,retryExit,retryClicks,retryRecord,preClickRuns,notifications:readFileSync(reportCapture,"utf8")};
  } finally { rmSync(temp,{recursive:true,force:true}); }
}

test("明確成功回應後可重載更新月曆，確認與打卡都僅一次", () => {
  const r=runCase({requireReload:true});
  assert.equal(r.exit,0,JSON.stringify(r));
  assert.equal(r.browser.pendingReloads,0);
  assert.equal(r.browser.reloadsAfterClick,1);
  assert.equal(r.browser.clicks,1);
  assert.equal(r.browser.confirmClicks,1);
  assert.equal(r.record.verification,"calendar_recorded");
});
test("沒有確認視窗的慢回應以不重載方式回讀", () => {
  const r=runCase({hasDialog:false});
  assert.equal(r.exit,0,JSON.stringify(r));
  assert.equal(r.browser.pendingReloads,0);
  assert.equal(r.browser.reloadsAfterClick,0);
  assert.equal(r.browser.clicks,1);
  assert.equal(r.browser.confirmClicks,0);
});
test("沒有確認視窗且原明細快取不更新，獨立唯讀頁對帳而不重點", () => {
  const r=runCase({hasDialog:false,requireFresh:true});
  assert.equal(r.exit,0,JSON.stringify(r));
  assert.equal(r.browser.clicks,1);
  assert.equal(r.browser.reloadsAfterClick,0);
  assert.equal(r.browser.pendingReloads,0);
  assert.ok(r.browser.freshReads>0);
  assert.equal(r.record.verification,"calendar_recorded");
});

test("leave 保留完整歷程，新增秒級紀錄須對應下班欄位", () => {
  const r=runCase({event:"leave",hasDialog:false});
  assert.equal(r.exit,0,JSON.stringify(r));
  assert.deepEqual(r.record.calendar.history.times,["09:25:00","09:32:05"]);
  assert.equal(r.record.calendar.history.leave,"09:32:05");
});

test("prepare 耗時不放寬本次視窗，使用 click 前時刻而非上游 TS", () => {
  const r=runCase({prepareSeconds:300,newTime:"09:37:05",hasDialog:false});
  assert.equal(r.exit,0,JSON.stringify(r));
  assert.equal(r.record.result.clickedAt,"2026-10-13T01:37:01.000Z");
});

for (const [label, options] of [
  ["同長度替換", {beforeTimes:["09:25:00","13:39:00"],afterTimes:["09:25:00","18:02:00"],newTime:"18:02:00",clockBase:"2026-10-13T10:01:58Z"}],
  ["舊紀錄重複次數減少", {beforeTimes:["09:25:00","09:25:00"],afterTimes:["09:25:00","09:32:05"]}],
  ["一次多筆新增", {afterTimes:["09:25:00","09:32:04","09:32:05"]}],
  ["arrive 卻改變下班欄位", {slotEvent:"leave"}],
  ["leave 卻改變上班欄位", {event:"leave",slotEvent:"arrive"}],
  ["同分鐘但 click 前的舊 append", {newTime:"09:32:00"}],
  ["prepare 期間的舊 append", {prepareSeconds:300}],
  ["晚於觀測時刻", {newTime:"09:33:00"}],
  ["手動事件同時變更兩欄", {event:"manual",slotEvent:"both"}],
  ["手動事件沒有對應欄位", {event:"manual",slotEvent:"none"}],
  ["跨台北午夜", {clockBase:"2026-10-13T15:59:58Z",newTime:"00:00:01"}],
  ["缺少秒數", {newTime:"09:32"}],
  ["reload 後明細無法重開不可降回摘要", {requireReload:true,detailLostOnReload:true,detailCannotOpen:true}],
]) {
  test("新增證明不足即 fail closed："+label, () => {
    const r=runCase(options);
    assert.equal(r.exit,24,JSON.stringify(r));
    assert.equal(r.browser.clicks,1);
    assert.equal(r.record.verification,"not_verified");
    assert.equal(r.record.reason,"punch_outcome_unknown");
  });
}
test("請求一直處理中即停止；不 reload 中斷、不第二次打卡", () => {
  const r=runCase({latency:1000});
  assert.equal(r.exit,24,JSON.stringify(r));
  assert.equal(r.browser.reloadsAfterClick,0);
  assert.equal(r.browser.clicks,1);
  assert.equal(r.record.reason,"punch_outcome_unknown");
});
test("確認探針失去連線時停止，不貿然重新載入", () => {
  const r=runCase({probeError:true});
  assert.equal(r.exit,24,JSON.stringify(r));
  assert.equal(r.browser.reloadsAfterClick,0);
  assert.equal(r.browser.clicks,1);
});
test("伺服器沒有新增時間時仍失敗，不因確認關閉就判成功", () => {
  const r=runCase({reject:true});
  assert.equal(r.exit,24,JSON.stringify(r));
  assert.equal(r.browser.clicks,1);
  assert.equal(r.record.verification,"not_verified");
});

test("可見今日明細明示本日無打卡資料，允許首筆打卡", () => {
  const r=runCase({emptyBaseline:true,emptyProof:true,abnormalPanel:true});
  assert.equal(r.exit,0,JSON.stringify(r));
  assert.equal(r.browser.clicks,1);
  assert.equal(r.record.verification,"calendar_recorded");
});
for (const options of [
  {}, {abnormalPanel:true}, {emptyProof:true,detailDate:"2026.10.12 星期一"},
  {emptyProof:true,detailDate:"2026.10.130 星期二"}, {emptyProof:true,noEmptyMessage:true}, {emptyProof:true,contradictoryTime:true},
  ...["view","date","section"].map(hiddenDetail => ({emptyProof:true,hiddenDetail})),
]) {
  test("空白日缺乏今日可見正向證據即拒絕："+JSON.stringify(options), () => {
    const r=runCase({emptyBaseline:true,reject:true,oldRecordDelay:25,...options});
    assert.equal(r.exit,25,JSON.stringify(r));
    assert.equal(r.browser.clicks,0);
    assert.equal(r.browser.reloadsBeforeClick,1);
    assert.equal(r.browser.reloadsAfterClick,0);
    assert.equal(r.record.reason,"calendar_baseline_not_ready");
  });
}
test("列已存在、舊時間延遲載入須先收為基準，拒絕打卡不可成功", () => {
  const r=runCase({emptyBaseline:true,oldRecordDelay:4,reject:true});
  assert.equal(r.exit,24,JSON.stringify(r));
  assert.deepEqual(r.record.baseline.todayTimes,["09:25"]);
  assert.equal(r.record.verification,"not_verified");
});

test("跨日舊頁先刷新並開啟今日明細，不要求使用者預先展開", () => {
  const r=runCase({detailInitiallyClosed:true,staleToday:true});
  assert.equal(r.exit,0,JSON.stringify(r));
  assert.equal(r.browser.reloadsBeforeClick,1);
  assert.equal(r.browser.detailOpens,1);
  assert.equal(r.record.baseline.history.date,"2026-10-13");
});
test("明確成功後 reload 關閉明細須重開，再以完整歷程對帳", () => {
  const r=runCase({requireReload:true,detailLostOnReload:true});
  assert.equal(r.exit,0,JSON.stringify(r));
  assert.equal(r.record.verification,"calendar_recorded");
  assert.equal(r.browser.pendingReloads,0);
  assert.equal(r.browser.clicks,1);
});
for (const missingLoadingSlots of [false,true]) test("明細空白載入佔位不可當成當日無紀錄："+missingLoadingSlots, () => {
  const r=runCase({emptyBaseline:true,emptyProof:true,detailLoadingUntil:4,oldRecordDelay:3,reject:true,missingLoadingSlots});
  assert.equal(r.exit,24,JSON.stringify(r));
  assert.deepEqual(r.record.baseline.history.times,["09:25:00"]);
});
test("月曆已有時間但明細暫報未打卡，不可接受空基準", () => {
  const r=runCase({emptyBaseline:true,emptyProof:true,calendarTimes:["09:29"]});
  assert.equal(r.exit,25,JSON.stringify(r));
  assert.equal(r.browser.clicks,0);
});
for (const event of ["arrive","leave"]) for (const present of [false,true]) test("僅驗既有 "+event+"，欄位存在="+present+"，永不新增", () => {
  const r=runCase({automatic:true,existingOnly:true,event,
    ...(present ? {beforeTimes:["09:25:00","09:26:00"],beforeLeave:"09:26:00"} : {emptyBaseline:true,emptyProof:true})});
  assert.equal(r.exit,present ? 0 : 25,JSON.stringify(r));
  assert.equal(r.browser.clicks,0);
  assert.equal(r.record.reason,present ? "already_recorded" : "existing_record_required");
  assert.equal(r.notifications,"");
  assert.equal(r.nativeState.punchOutcomeUnknownArrive,undefined);
  assert.equal(r.nativeState.punchOutcomeUnknownLeave,undefined);
});
for (const event of ["arrive","leave"]) test("手動已有紀錄仍允許首次自動 "+event+"，保留舊歷程並新增一次", () => {
  const r=runCase({automatic:true,quiet:true,event,repeatAfterSuccess:true,keepFirstArrive:true,beforeTimes:["09:25:00","09:26:00"],beforeLeave:"09:26:00"});
  assert.equal(r.exit,0,JSON.stringify(r));
  assert.equal(r.browser.clicks,1);
  assert.equal(r.record.verification,"calendar_recorded");
  assert.deepEqual(r.record.calendar.history.times,["09:25:00","09:26:00","09:32:05"]);
  assert.equal(r.record.calendar.history.arrive,"09:25:00");
  assert.equal(r.record.calendar.history.leave,"09:32:05");
  assert.equal(r.nativeState[event === "arrive" ? "didArrive" : "didLeave"],true);
  assert.equal(r.retryExit,0);
  assert.equal(r.retryClicks,1);
  assert.equal(r.retryRecord.reason,"automatic_already_completed");
  assert.equal(r.retryRecord.result.clicked,false);
  assert.equal(r.notifications,"");
});
for (const event of ["arrive","leave"]) test("自動 "+event+" 不接受替換舊紀錄充當新增", () => {
  const r=runCase({automatic:true,quiet:true,event,keepFirstArrive:true,beforeTimes:["09:25:00","09:26:00"],beforeLeave:"09:26:00",afterTimes:["09:25:00","09:32:05"]});
  assert.equal(r.exit,24,JSON.stringify(r));
  assert.equal(r.record.reason,"punch_outcome_unknown");
  assert.equal(r.nativeState[event === "arrive" ? "didArrive" : "didLeave"],false);
});
test("AppleScript UTF-8 保留未打卡中文字串，辨識今日已上班但未下班", () => {
  const r=runCase({automatic:true,quiet:true,existingOnly:true});
  assert.equal(r.exit,0,JSON.stringify(r));
  assert.equal(r.browser.clicks,0);
  assert.equal(r.record.verification,"existing_recorded");
  assert.equal(r.record.baseline.history.leave,null);
});
test("自動下班尚未打卡時仍執行一次，禁通知不改變對帳", () => {
  const r=runCase({automatic:true,event:"leave",quiet:true});
  assert.equal(r.exit,0,JSON.stringify(r));
  assert.equal(r.browser.clicks,1);
  assert.equal(r.record.verification,"calendar_recorded");
  assert.equal(r.notifications,"");
});
test("點擊後 TERM 必須持久化 unknown，重啟也不再點擊", () => {
  const r=runCase({automatic:true,event:"leave",quiet:true,terminateAfterClick:true,retryAfterAbort:true});
  assert.equal(r.exit,24,JSON.stringify(r));
  assert.equal(r.browser.clicks,1);
  assert.equal(r.record.reason,"punch_outcome_unknown");
  assert.equal(r.nativeState.punchOutcomeUnknownLeave,true);
  assert.equal(r.retryExit,24);
  assert.equal(r.retryClicks,1);
  assert.equal(r.notifications,"");
});
test("點擊欄位不是 boolean 不得清除 unknown 或重送", () => {
  const r=runCase({automatic:true,event:"leave",quiet:true,ambiguousClicked:true,retryAfterAbort:true});
  assert.equal(r.exit,24,JSON.stringify(r));
  assert.equal(r.nativeState.punchOutcomeUnknownLeave,true);
  assert.equal(r.retryExit,24);
  assert.equal(r.retryClicks,1);
});
for (const widget of ["widgetMissing","widgetHidden"]) {
  test(widget+" 且無 dialog 時等待逾時，不重載或重送", () => {
    const r=runCase({[widget]:true,hasDialog:false,latency:1000});
    assert.equal(r.exit,24,JSON.stringify(r));
    assert.equal(r.browser.reloadsAfterClick,0);
    assert.equal(r.browser.clicks,1);
    assert.notEqual(r.record.confirm.reason,"no_confirmation_needed");
  });
}

test("一般提示關閉不算成功回應，不得重載", () => {
  const r=runCase({genericDialog:true,reject:true});
  assert.equal(r.browser.confirmClicks,0);
  assert.equal(r.exit,24,JSON.stringify(r));
  assert.equal(r.browser.reloadsAfterClick,0);
  assert.equal(r.browser.clicks,1);
});

test("元件與 dialog 消失時不點擊頁面其他確定按鈕", () => {
  const r=runCase({widgetMissing:true,hasDialog:false,unrelatedConfirm:true,latency:1000});
  assert.equal(r.exit,24,JSON.stringify(r));
  assert.equal(r.browser.reloadsAfterClick,0);
  assert.equal(r.browser.confirmClicks,0);
  assert.equal(r.browser.clicks,1);
});

test("104秒級紀錄與點擊同秒可對帳，不誤拒絕正常新增", () => {
  const r=runCase({clockBase:"2026-10-13T01:32:00.500Z",newTime:"09:32:01"});
  assert.equal(r.exit,0,JSON.stringify(r));
  assert.equal(r.record.verification,"calendar_recorded");
});
for (const slotEvent of ["arrive", "leave"]) {
  test("manual僅允許唯一對應新增的"+slotEvent+"欄位", () => {
    const r=runCase({event:"manual",slotEvent});
    assert.equal(r.exit,0,JSON.stringify(r));
    assert.equal(r.record.verification,"calendar_recorded");
  });
}

for (const unavailable of ["missingHome", "ambiguousHome"]) {
  test(unavailable+" 時不選請假分頁、不打卡", () => {
    const r=runCase({[unavailable]:true,quiet:true});
    assert.equal(r.exit,25,JSON.stringify(r));
    assert.equal(r.record.reason,"home_tab_unavailable");
    assert.equal(r.browser.clicks,0);
    assert.equal(r.notifications,"");
  });
}
test("選定首頁消失時不得另開分頁補點", () => {
  const r=runCase({tabGone:true,quiet:true});
  assert.notEqual(r.exit,0);
  assert.equal(r.browser.clicks,0);
  assert.equal(r.browser.resolutions,1);
});
test("同一分頁切到請假模組，即使有打卡按鈕也不點", () => {
  const r=runCase({wrongPage:true,quiet:true});
  assert.notEqual(r.exit,0);
  assert.equal(r.record.result.reason,"unexpected_page");
  assert.equal(r.browser.clicks,0);
  assert.equal(r.browser.confirmClicks,0);
});
test("無確認視窗的獨立明細仍使用首次選定分頁", () => {
  const r=runCase({hasDialog:false,requireFresh:true});
  assert.equal(r.exit,0,JSON.stringify(r));
  assert.ok(r.browser.freshReads>0);
  assert.equal(r.browser.resolutions,1);
  assert.equal(r.browser.clicks,1);
});

for (const event of ["arrive", "leave"]) {
  for (const blockedEvent of ["arrive", "leave"]) {
    test(`點擊前 ${blockedEvent} 明細失敗只阻擋同事件 ${event}`, () => {
      const field="automationBlocked"+blockedEvent[0].toUpperCase()+blockedEvent.slice(1)+"Reason";
      const r=runCase({event,automatic:true,keepFirstArrive:true,initialState:{[field]:"calendar_baseline_not_ready"}});
      assert.equal(r.exit,event===blockedEvent ? 26 : 0,JSON.stringify(r));
      assert.equal(r.browser.clicks,event===blockedEvent ? 0 : 1);
      assert.equal(r.nativeState[field],"calendar_baseline_not_ready");
    });
  }
  test(`舊版早上 baseline 鎖定按唯一 attempt 時間歸因：${event}`, () => {
    const at="2026-10-13T01:30:00Z";
    const r=runCase({event,automatic:true,initialState:{automationBlockedReason:"calendar_baseline_not_ready",automationBlockedAt:at,lastArriveAttemptAt:at}});
    assert.equal(r.exit,event==="arrive" ? 26 : 0,JSON.stringify(r));
    assert.equal(r.browser.clicks,event==="arrive" ? 0 : 1);
  });
}
for (const state of [
  {automationBlockedReason:"login_required"},
  {automationBlockedReason:"calendar_baseline_not_ready"},
  {automationBlockedReason:"calendar_baseline_not_ready",automationBlockedAt:"same",lastArriveAttemptAt:"same",lastLeaveAttemptAt:"same"},
]) {
  test("全域／歧義 legacy 保護不因事件隔離放行："+JSON.stringify(state), () => {
    const r=runCase({event:"leave",initialState:state});
    assert.equal(r.exit,26,JSON.stringify(r));
    assert.equal(r.browser.clicks,0);
  });
}
test("baseline 失敗保留有效最後快照而非多出右括號", () => {
  const r=runCase({noDetail:true});
  assert.equal(r.exit,25,JSON.stringify(r));
  assert.equal(r.record.reason,"calendar_baseline_not_ready");
  assert.notEqual(r.record.result.reason,"invalid_result_json");
  assert.deepEqual(r.record.result,r.record.baseline);
  assert.equal(r.nativeState.automationBlockedArriveReason,"calendar_baseline_not_ready");
  assert.equal(r.nativeState.automationBlockedReason,undefined);
});

for (const event of ["arrive","leave"]) {
  test(event+" 點擊前失敗跨子程序最多三次，耗盡才通知且不全域鎖", () => {
    const r=runCase({event,automatic:true,noDetail:true,preClickAttempts:4});
    const scope=event==="arrive" ? "Arrive" : "Leave";
    assert.equal(r.exit,25,JSON.stringify(r));
    assert.deepEqual(r.preClickRuns.map(x=>x.exit),[25,25,26]);
    assert.deepEqual(r.preClickRuns.map(x=>x.state["preClickFailureCount"+scope]),[2,3,3]);
    assert.ok(r.preClickRuns.every(x=>x.browser.clicks===0 && !x.state.automationBlockedReason));
    assert.equal(r.notifications,"notify\n");
  });
  test(event+" 點擊前故障恢復後只成功一次，重啟不重打", () => {
    const r=runCase({event,automatic:true,noDetail:true,keepFirstArrive:true,recoverAfterFirst:true,preClickAttempts:3});
    assert.equal(r.exit,25,JSON.stringify(r));
    assert.deepEqual(r.preClickRuns.map(x=>x.exit),[0,0],JSON.stringify(r));
    assert.deepEqual(r.preClickRuns.map(x=>x.browser.clicks),[1,1]);
    assert.ok(r.preClickRuns.every(x=>x.state[event==="arrive" ? "didArrive" : "didLeave"]));
  });
}
