// 執行原始 JXA 與 mock Application；不接觸任何原生應用程式。
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const source = fs.readFileSync(require('node:path').join(__dirname, '../scripts/ensure_chrome_home.js'), 'utf8');
const HOME = 'https://pro.104.com.tw/psc2';

function scenario(options = {}) {
  const events = [];
  let front = options.front || 'Editor';
  let frontWindow = null;
  let nextTabId = 1;
  let rows = options.windows || [{title: '文件', profile: '測試工作', urls: ['https://example.org']}];
  let urlReads = 0;
  let axOverride = options.ax;
  const windows = [];
  function makeTab(url, title, role = 'original') {
    const id = String(nextTabId++);
    const tab = {role, currentUrl: url,
      id: () => {if (role === 'own' && options.unknownId) throw Error('unknown id'); return id;},
      url: () => {if (role === 'own' && options.urlError) throw Error('unknown URL');
        return options.urlRace && role === 'original' && ++urlReads > 1 ? HOME : tab.currentUrl;},
      title: () => title,
      close: () => {events.push('close:' + role); const tabs = tab.owner.tabs(); tabs.splice(tabs.indexOf(tab), 1);}};
    return tab;
  }
  function addWindow(row) {
    const tabs = row.urls.map(url => makeTab(url, row.activeTitle ?? row.title));
    let activeIndex = 1;
    const win = {id: () => String(windows.indexOf(win) + 1), mode: () => row.mode || 'normal',
      name: () => row.title, tabs: () => tabs, activeTab: () => tabs[0],
      profile: row.profile, selectManually: index => {activeIndex = index;}};
    tabs.forEach(tab => {tab.owner = win;});
    Object.defineProperty(win, 'activeTabIndex', {get: () => () => activeIndex,
      set: index => {activeIndex = index; events.push('active:' + row.profile);}});
    Object.defineProperty(win, 'index', {get: () => () => frontWindow === win ? 1 : 2,
      set: index => {assert.equal(index, 1); frontWindow = win; events.push('raise:' + win.id());}});
    const push = tabs.push.bind(tabs);
    win.tabs.push = tab => { if (options.createError) throw Error('mock create error');
      if (options.pushRace) {const manual = makeTab(HOME, row.title, 'manual'); manual.owner = win; push(manual);}
      events.push('tab:' + row.profile); tab.owner = win; push(tab); activeIndex = tabs.length;
      if (options.navigateOwn) tab.currentUrl = options.navigateOwn;
      if (options.extraTab) {const extra = makeTab('https://unrelated.example/', row.title, 'other'); extra.owner = win; push(extra);}
    };
    windows.push(win);
    if (!frontWindow) frontWindow = win;
    return win;
  }
  rows.forEach(addWindow);
  const chrome = {running: () => options.closed !== true,
    windows: () => { if (options.closed) throw Error('不能向已關閉Chrome送事件'); return [frontWindow, ...windows.filter(w => w !== frontWindow)].filter(Boolean); },
    Tab: props => makeTab(props.url, '', 'own')};
  const editor = {name: () => 'Editor'};
  Object.defineProperty(editor, 'frontmost', {set: value => { if (value) {front = 'Editor'; events.push('restore');} }});
  const proc = {name: () => 'Google Chrome', windows: () => (axOverride || windows.map(w => w.name() + ' - Google Chrome - ' + w.profile)).map(name => ({name: () => name}))};
  Object.defineProperty(proc, 'frontmost', {set: value => {if (value) {front = 'Chrome'; events.push('foreground');}}});
  const items = (options.menuItems || ['測試工作']).map(name => ({name: () => name,
    click: () => { events.push('profile:' + name); if (!options.selectionFails) {
      frontWindow = addWindow({title: '新分頁', profile: name, urls: options.profileUrls || ['chrome://newtab/']});
      if (options.foreignSelectionChange) windows[0].selectManually(2);
    } }}));
  proc.menuBars = [{menuBarItems: {byName: name => ({exists: () => name === (options.menuBar || '設定檔'),
    click: () => events.push('menu:' + name),
    menus: [{menuItems: () => items}]})}}];
  const processes = {byName: name => {assert.equal(name, 'Google Chrome'); return proc;},
    whose: query => () => [front === 'Editor' ? editor : proc]};
  const system = {applicationProcesses: processes, keyCode: key => {assert.equal(key, 53); events.push('escape');}};
  const context = vm.createContext({Application: name => {events.push('app:' + name);
    if (options.axError && name === 'System Events') throw Error('AX denied');
    return name === 'Google Chrome' ? chrome : system;}, delay: () => {}, JSON});
  vm.runInContext(source, context, {timeout: 1000});
  let result, error;
  try { result = JSON.parse(vm.runInContext('run(' + JSON.stringify([options.phase || 'ensure', '測試工作']) + ')', context, {timeout: 1000})); }
  catch (e) { error = e; }
  return {result, error, events, windows, front, frontWindow};
}

let count = 0;
let failures = 0;
function check(name, fn) {try {fn(); count++; console.log('PASS ' + name);}
  catch (error) {failures++; console.error('FAIL ' + name + '\n' + error.stack);}}
check('缺頁僅建立一頁，還原 active index / 前景', () => {
  const s = scenario(); assert.equal(s.result.status, 'created');
  assert.equal(s.windows[0].tabs().length, 2); assert.equal(s.windows[0].activeTabIndex(), 1);
  assert.equal(s.front, 'Editor'); assert.equal(s.events.filter(e => e.startsWith('tab:')).length, 1);
});
for (const url of [HOME, HOME + '/', HOME + '?m=b', HOME + '/?m=b&m=b', 'https://bsignin.104.com.tw/login']) {
  check('已有頁 no-op ' + url, () => {
    const s = scenario({windows: [{title: '任意', profile: '測試工作', urls: ['https://example.org', url]}]});
    assert.equal(s.result.status, 'existing'); assert(!s.events.some(e => e.startsWith('tab:')));
  });
}
for (const url of ['http://pro.104.com.tw/psc2', HOME + 'evil', HOME + '?m=a', HOME + '?m=b&m=a',
                   'https://pro.104.com.tw.evil/psc2', 'https://bsignin.104.com.tw.evil/', 'https://evil/@pro.104.com.tw/psc2']) {
  check('相似網址不當已有頁 ' + url, () => {
    assert.equal(scenario({windows: [{title: '104', profile: '測試工作', urls: [url]}]}).result.status, 'created');
  });
}
check('只在他 profile 已有頁，選精確測試工作後補頁', () => {
  const s = scenario({windows: [{title: '他人', profile: '別人', urls: [HOME]}]});
  assert.equal(s.result.status, 'created'); assert(s.events.includes('profile:測試工作'));
  assert.deepEqual(s.events.filter(e => e.startsWith('tab:')), ['tab:測試工作']); assert.equal(s.front, 'Editor');
});
check('選 profile 後已有登入頁則 no-op', () => {
  const s = scenario({windows: [], profileUrls: ['https://bsignin.104.com.tw/']});
  assert.equal(s.result.status, 'existing'); assert(!s.events.some(e => e.startsWith('tab:'))); assert.equal(s.front, 'Editor');
});
check('Profiles 英文選單相容', () => {
  assert.equal(scenario({windows: [], menuBar: 'Profiles'}).result.status, 'created');
});
for (const opts of [{menuItems: ['測試工作其他']}, {menuItems: ['測試工作', '測試工作']}, {selectionFails: true}]) {
  check('選單缺失或模糊停止 ' + JSON.stringify(opts), () => {
    const s = scenario({windows: [], ...opts}); assert.equal(s.result.status, 'profile_unavailable');
    assert(!s.events.some(e => e.startsWith('tab:'))); assert.equal(s.front, 'Editor');
    if (!opts.selectionFails) assert(s.events.includes('escape'));
  });
}
for (const opts of [{ax: ['文件 - Google Chrome - 測試工作', '文件 - Google Chrome - 測試工作']},
                   {ax: ['錯誤 - Google Chrome - 測試工作']},
                   {windows: [{title: '重名', profile: '測試工作', urls: ['x']}, {title: '重名', profile: '別人', urls: ['x']}]}]) {
  check('關聯不確定 fail closed ' + JSON.stringify(opts), () => {
    const s = scenario(opts); assert(s.error || ['ambiguous', 'profile_unavailable'].includes(s.result.status));
    assert(!s.events.some(e => e.startsWith('tab:')));
  });
}
check('相似profile後綴不誤認為測試工作', () => {
  const s = scenario({windows: [{title: '文件', profile: '測試工作其他', urls: [HOME]}]});
  assert.equal(s.result.status, 'created'); assert(s.events.includes('profile:測試工作'));
});
check('Chrome closed 不送 AX 或開啟', () => {
  const s = scenario({closed: true}); assert.equal(s.result.status, 'closed');
  assert.deepEqual(s.events, ['app:Google Chrome']);
});
check('inspect 不選 profile 不補頁', () => {
  const s = scenario({phase: 'inspect', windows: []}); assert.equal(s.result.status, 'profile_missing');
  assert(!s.events.some(e => /^(tab|profile|foreground):?/.test(e)));
});
check('AX 錯誤停止', () => { const s = scenario({axError: true}); assert(s.error); });
check('foreign雙newtab及無痕不阻擋測試工作existing', () => {
  const s = scenario({windows: [
    {title: '新分頁', profile: '別人', urls: ['chrome://newtab/']},
    {title: '新分頁', profile: '無痕', urls: ['chrome://newtab/']},
    {title: '測試工作工作', profile: '測試工作', urls: [HOME]}
  ]});
  assert.equal(s.result.status, 'existing');
  assert(!s.events.some(e => e.startsWith('tab:')));
});
check('現場非目標profile grouped AX不阻斷測試工作', () => {
  const title = '範例研究頁';
  const s = scenario({windows: [
    {title, profile: '測試研究', urls: ['https://gemini.google.com/']},
    {title: '文件', profile: '測試工作', urls: ['https://example.org']}
  ], ax: [title + ' - 屬於「範例群組」群組 - Google Chrome - 測試研究',
           '文件 - Google Chrome - 測試工作']});
  assert.equal(s.result.status, 'created');
  assert.deepEqual(s.events.filter(e => e.startsWith('tab:')), ['tab:測試工作']);
});
check('目標群組完整後綴仍精確選取', () => {
  const s = scenario({ax: ['文件 - 屬於「範例群組」群組 - Google Chrome - 測試工作']});
  assert.equal(s.result.status, 'created');
  assert.deepEqual(s.events.filter(e => e.startsWith('tab:')), ['tab:測試工作']);
});
check('同profile跨視窗已有首頁不建立', () => {
  const s = scenario({windows: [
    {title: '文件甲', profile: '測試工作', urls: ['https://example.org']},
    {title: '文件乙', profile: '測試工作', urls: [HOME]}
  ]});
  assert.equal(s.result.status, 'existing');
  assert(!s.events.some(e => e.startsWith('tab:')));
});
check('建立前重查URL避免競態重複', () => {
  const s = scenario({urlRace: true}); assert.equal(s.result.status, 'existing');
  assert(!s.events.some(e => e.startsWith('tab:')));
});
check('建立失敗仍還原active及前景', () => {
  const s = scenario({windows: [], createError: true}); assert(s.error);
  assert.equal(s.front, 'Editor'); assert.equal(s.windows[0].activeTabIndex(), 1);
});
check('最後query後插入手動首頁，只回收自己的新頁且保留其他頁', () => {
  const s = scenario({pushRace: true, extraTab: true});
  assert(!s.error, s.error?.stack);
  assert.equal(s.result.status, 'existing');
  assert.deepEqual(s.windows[0].tabs().map(t => t.role), ['original', 'manual', 'other']);
  assert.deepEqual(s.events.filter(e => e.startsWith('close:')), ['close:own']);
});
for (const opts of [{navigateOwn: 'https://different.example/pending'},
                    {navigateOwn: 'https://bsignin.104.com.tw/'}, {urlError: true}, {unknownId: true}]) {
  check('導航或URL/identity未知保留新頁 ' + JSON.stringify(opts), () => {
    const s = scenario({pushRace: true, ...opts});
    assert(s.windows[0].tabs().some(t => t.role === 'manual'));
    assert(s.windows[0].tabs().some(t => t.role === 'own'));
    assert(!s.events.some(e => e.startsWith('close:')));
  });
}
check('原Chrome foreign前景還原精確window，foreign active index不重設', () => {
  const s = scenario({front: 'Chrome', foreignSelectionChange: true, windows: [
    {title: '外部工作', profile: '別人', urls: ['https://example.org', 'https://example.com']},
    {title: '另一視窗', profile: '別人2', urls: ['https://example.net']}
  ]});
  assert(!s.error, s.error?.stack);
  assert.equal(s.result.status, 'created');
  assert.equal(s.front, 'Chrome');
  assert.equal(s.frontWindow, s.windows[0]);
  assert.equal(s.windows[0].activeTabIndex(), 2);
  assert(!s.events.includes('active:別人'));
  assert(!s.events.includes('active:別人2'));
});
// 實機已觀測的 AX 記憶體與 Chrome 喇叭裝飾，各自及組合都應保留已有首頁。
for (const [name, windowSuffix, axSuffix] of [
  ['高記憶體', '', ' - 高記憶體用量 - 805 MB'],
  ['喇叭', ' 🔊', ''],
  ['兩者組合', ' 🔊', ' - 高記憶體用量 - 805 MB']
]) {
  check('原生裝飾已有頁 no-op：' + name, () => {
    const s = scenario({windows: [{title: '文件' + windowSuffix, activeTitle: '文件',
      profile: '測試工作', urls: [HOME]}],
      ax: ['文件' + axSuffix + ' - Google Chrome - 測試工作']});
    assert(!s.error, s.error?.stack);
    assert.equal(s.result.status, 'existing');
    assert.deepEqual(s.events, ['app:Google Chrome', 'app:System Events']);
    assert.equal(s.windows[0].tabs().length, 1);
  });
}
for (const memory of ['1', '806', '12345']) {
  check('記憶體整數可變 ' + memory, () => {
    const s = scenario({windows: [{title: '文件 🔊', activeTitle: '文件', profile: '測試工作', urls: [HOME]}],
      ax: ['文件 - 高記憶體用量 - ' + memory + ' MB - Google Chrome - 測試工作']});
    assert.equal(s.result.status, 'existing');
    assert.deepEqual(s.events, ['app:Google Chrome', 'app:System Events']);
  });
}
for (const [name, windowTitle, activeTitle, head] of [
  ['未知 AX', '文件', '文件', '文件 - 未知'],
  ['記憶體 spoof', '文件', '文件', '文件 - 高記憶體用量 - 805 MB evil'],
  ['記憶體換行', '文件', '文件', '文件 - 高記憶體用量 - 805 MB\n'],
  ['記憶體單位', '文件', '文件', '文件 - 高記憶體用量 - 805 GB'],
  ['記憶體語言', '文件', '文件', '文件 - High memory usage - 805 MB'],
  ['記憶體小數', '文件', '文件', '文件 - 高記憶體用量 - 805.5 MB'],
  ['記憶體任意值', '文件', '文件', '文件 - 高記憶體用量 - many MB'],
  ['記憶體與群組未觀測組合', '文件', '文件', '文件 - 高記憶體用量 - 805 MB - 屬於「研究」群組'],
  ['AX 喇叭未觀測', '文件 🔊', '文件', '文件 🔊'],
  ['window 未知', '文件 - 未知', '文件', '文件'],
  ['window 喇叭 spoof', '文件 🔊 evil', '文件', '文件'],
  ['window 雙喇叭', '文件 🔊 🔊', '文件', '文件'],
  ['window 記憶體未觀測', '文件 - 高記憶體用量 - 805 MB', '文件', '文件'],
  ['active 真不一致', '文件 🔊', '不同文件', '文件 - 高記憶體用量 - 805 MB'],
  ['window 真不一致', '不同文件 🔊', '文件', '文件 - 高記憶體用量 - 805 MB'],
  ['群組 spoof', '文件', '文件', '文件 - 屬於「研究」群組 evil'],
  ['群組換行', '文件', '文件', '文件 - 屬於「研究」群組\n']
]) {
  check('裝飾不確定停止：' + name, () => {
    const s = scenario({windows: [{title: windowTitle, activeTitle, profile: '測試工作', urls: [HOME]}],
      ax: [head + ' - Google Chrome - 測試工作']});
    assert(!s.error, s.error?.stack);
    assert.equal(s.result.status, 'ambiguous');
    assert.deepEqual(s.events, ['app:Google Chrome', 'app:System Events']);
  });
}
for (const profile of ['測試工作', '別人']) {
  for (const suffix of ['', ' 🔊', ' - 未知']) {
    check('canonical 重名含不同裝飾停止 ' + profile + suffix, () => {
      const s = scenario({windows: [
        {title: '文件 🔊', activeTitle: '文件', profile: '測試工作', urls: [HOME]},
        {title: '文件' + suffix, activeTitle: '文件', profile, urls: ['https://example.org']}
      ], ax: ['文件 - 高記憶體用量 - 805 MB - Google Chrome - 測試工作']});
      assert.equal(s.result.status, 'ambiguous');
      assert.deepEqual(s.events, ['app:Google Chrome', 'app:System Events']);
    });
  }
}
check('裝飾不放寬 profile 完整後綴', () => {
  const s = scenario({phase: 'inspect', windows: [
    {title: '文件 🔊', activeTitle: '文件', profile: '測試工作其他', urls: [HOME]}
  ], ax: ['文件 - 高記憶體用量 - 805 MB - Google Chrome - 測試工作其他']});
  assert.equal(s.result.status, 'profile_missing');
  assert.deepEqual(s.events, ['app:Google Chrome', 'app:System Events']);
});
check('不同 canonical 含原生裝飾不影響跨視窗首頁', () => {
  const s = scenario({windows: [
    {title: '新分頁', profile: '測試工作', urls: ['chrome://newtab/']},
    {title: '文件 🔊', activeTitle: '文件', profile: '測試工作', urls: [HOME]},
    {title: '其他 🔊', activeTitle: '其他', profile: '別人', urls: ['https://example.org']}
  ], ax: ['新分頁 - Google Chrome - 測試工作',
           '文件 - 高記憶體用量 - 805 MB - Google Chrome - 測試工作',
           '其他 - Google Chrome - 別人']});
  assert.equal(s.result.status, 'existing');
  assert.deepEqual(s.events, ['app:Google Chrome', 'app:System Events']);
});
// 不一致的目標 window name 仍是身分線索，不能消失後讓 foreign 同名窗獲選。
for (const windowSuffix of ['', ' 🔊']) {
  for (const axSuffix of ['', ' - 屬於「研究」群組', ' - 高記憶體用量 - 805 MB']) {
    for (const phase of ['inspect', 'ensure']) {
      for (const foreignHome of [false, true]) {
        check('真不一致與 foreign 重名組合停止 ' + JSON.stringify([windowSuffix, axSuffix, phase, foreignHome]), () => {
          const s = scenario({phase, windows: [
            {title: '文件' + windowSuffix, activeTitle: '不同文件', profile: '測試工作', urls: ['https://example.org']},
            {title: '文件' + windowSuffix, activeTitle: '文件', profile: '別人', urls: [foreignHome ? HOME : 'https://example.org']}
          ], ax: ['文件' + axSuffix + ' - Google Chrome - 測試工作',
                   '文件' + axSuffix + ' - Google Chrome - 別人']});
          assert(!s.error, s.error?.stack);
          assert.equal(s.result.status, 'ambiguous');
          assert.deepEqual(s.events, ['app:Google Chrome', 'app:System Events']);
        });
      }
    }
  }
}
console.log('TOTAL ' + count);
if (failures) {console.error('FAILED ' + failures); process.exitCode = 1;}
