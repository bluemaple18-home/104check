// JXA 僅使用 Chrome 字典與原生 AX；不執行網頁 JavaScript。
function isHome(url) {
    return /^https:\/\/pro\.104\.com\.tw\/psc2\/?(?:\?m=b(?:&m=b)*)?$/.test(url) ||
        /^https:\/\/bsignin\.104\.com\.tw(?:[/?#]|$)/.test(url);
}

function inspectChrome(chrome, process, profile) {
    function matchesAXTitle(title, head) {
        if (!title || head.slice(0, title.length) !== title) return false;
        var decoration = head.slice(title.length);
        var allowed = /^(?: - 屬於「.+」群組| - 高記憶體用量 - [0-9]+ MB)?$/.exec(decoration);
        return allowed !== null && allowed[0] === decoration;
    }
    var windows = chrome.windows().filter(function (w) { return w.mode() === 'normal'; }).map(function (w) {
        var title = w.activeTab().title();
        var name = w.name();
        return {window: w, title: title, name: name, verified: !!title && (name === title || name === title + ' 🔊')};
    });
    var suffix = ' - Google Chrome - ' + profile;
    var axNames = process.windows().map(function (w) { return w.name(); }).filter(function (name) {
        return name.slice(-suffix.length) === suffix;
    });
    var targets = [];
    for (var i = 0; i < axNames.length; i++) {
        var head = axNames[i].slice(0, -suffix.length);
        var matches = windows.filter(function (w) {
            // active 與 window name 都保留為候選線索；不一致不能消除跨 profile 碰撞。
            var titles = [w.title, w.name];
            if (typeof w.name === 'string' && w.name.slice(-3) === ' 🔊') titles.push(w.name.slice(0, -3));
            return titles.some(function (title) {
                return matchesAXTitle(title, head);
            });
        });
        if (matches.length !== 1 || targets.indexOf(matches[0].window) !== -1) return {status: 'ambiguous'};
        // 未驗證的同名候選也不能被略過；未知裝飾不得消除跨 profile 碰撞。
        if (!matches[0].verified || !matchesAXTitle(matches[0].title, head)) return {status: 'ambiguous'};
        targets.push(matches[0].window);
    }
    // 只驗目標 AX 視窗；其他設定檔的群組、重名或無痕視窗不構成阻擋。
    for (var j = 0; j < targets.length; j++) {
        if (targets[j].tabs().some(function (t) { return isHome(t.url()); })) {
            return {status: 'existing', targets: targets};
        }
    }
    return {status: targets.length ? 'missing' : 'profile_missing', targets: targets};
}

function selectProfile(system, process, profile) {
    var bar = process.menuBars[0];
    var entries = ['設定檔', 'Profiles'].map(function (name) { return bar.menuBarItems.byName(name); })
        .filter(function (item) { return item.exists(); });
    if (entries.length !== 1) return false;
    var selected = false;
    try {
        entries[0].click();
        var items = entries[0].menus[0].menuItems().filter(function (item) { return item.name() === profile; });
        if (items.length !== 1) return false;
        items[0].click();
        selected = true;
        return true;
    } finally {
        if (!selected) system.keyCode(53); // 選單不確定時用 Escape 收回，不送網頁操作。
    }
}

function tabIdentity(tab) {
    var id = tab.id();
    if ((typeof id !== 'string' && typeof id !== 'number') || !/^\d+$/.test(String(id))) {
        throw Error('unknown_tab_identity');
    }
    return String(id);
}

function discardOwnDuplicate(created, originals, targets, home) {
    var closeable = false;
    try {
        var id = tabIdentity(created);
        if (originals.indexOf(id) !== -1) return false;
        var ownMatches = 0;
        var duplicate = false;
        targets.forEach(function (w) {
            w.tabs().forEach(function (tab) {
                if (tabIdentity(tab) === id) ownMatches++;
                else if (isHome(tab.url())) duplicate = true;
            });
        });
        // 原生 URL getter 會反映 pending 導航；只有仍為本輪精確 URL 才可回收。
        closeable = ownMatches === 1 && duplicate && created.url() === home && tabIdentity(created) === id;
    } catch (error) {
        return false; // URL／identity 不明時保留，不能猜測關頁。
    }
    if (closeable) created.close();
    return closeable;
}

function run(argv) {
    var phase = argv[0];
    var profile = argv[1];
    if ((phase !== 'inspect' && phase !== 'ensure') || !profile) throw Error('invalid_arguments');
    var chrome = Application('Google Chrome');
    if (!chrome.running()) return JSON.stringify({status: 'closed'});
    var system = Application('System Events');
    var process = system.applicationProcesses.byName('Google Chrome');
    var state = inspectChrome(chrome, process, profile);
    if (phase === 'inspect' || state.status === 'existing' || state.status === 'ambiguous') {
        return JSON.stringify({status: state.status});
    }
    var foreground = system.applicationProcesses.whose({frontmost: true})();
    if (foreground.length !== 1) return JSON.stringify({status: 'ambiguous'});
    var frontWindows = foreground[0].name() === 'Google Chrome' ? chrome.windows() : [];
    var frontWindowId = frontWindows.length ? String(frontWindows[0].id()) : null;
    var changedFront = false;
    try {
        if (state.status === 'profile_missing') {
            changedFront = true;
            process.frontmost = true;
            if (!selectProfile(system, process, profile)) return JSON.stringify({status: 'profile_unavailable'});
            // 原生選單可能非同步建立視窗；固定次數，不能無限等待。
            for (var attempt = 0; attempt < 4; attempt++) {
                if (!chrome.running()) return JSON.stringify({status: 'closed'});
                state = inspectChrome(chrome, process, profile);
                if (state.status !== 'profile_missing') break;
                delay(0.2);
            }
        }
        // 建立前重新查 profile、active title 與所有 target URL。
        if (!chrome.running()) return JSON.stringify({status: 'closed'});
        state = inspectChrome(chrome, process, profile);
        if (state.status === 'profile_missing') return JSON.stringify({status: 'profile_unavailable'});
        if (state.status !== 'missing') return JSON.stringify({status: state.status});
        var target = state.targets[0];
        var active = target.activeTabIndex();
        var originals = [];
        state.targets.forEach(function (w) {
            originals = originals.concat(w.tabs().map(tabIdentity));
        });
        var home = 'https://pro.104.com.tw/psc2';
        var created = chrome.Tab({url: home});
        var deduplicated = false;
        try {
            target.tabs.push(created);
            deduplicated = discardOwnDuplicate(created, originals, state.targets, home);
        } finally {
            if (target.activeTabIndex() !== active) target.activeTabIndex = active;
        }
        return JSON.stringify({status: deduplicated ? 'existing' : 'created'});
    } finally {
        // 只還原本輪變更的 target；若原前景是 Chrome，再還原原視窗順序。
        if (changedFront) {
            try {
                if (frontWindowId !== null && chrome.running()) {
                    var original = chrome.windows().filter(function (w) { return String(w.id()) === frontWindowId; });
                    if (original.length === 1) original[0].index = 1;
                }
            } finally {
                foreground[0].frontmost = true;
            }
        }
    }
}
