// carTerm on a phone (technical-design.md §21): the tabs of the services of one network (§23.14),
// and what one of them shows.
import palettes from './themes.js';
import { Screen } from './screen.js';
import { Typing } from './typing.js';
import { Viewer, from as picturesFrom } from './pictures.js';
import { Keyboard, computer } from './keyboard.js';
import { Pane } from './pane.js';
import { Desk } from './desk.js';
import { Files, icons as shapesOf, isPicture, nameOf, folderOf, when } from './files.js';
import { Doc, idOf, placeOf } from './file.js';
import { Git } from './git.js';
import { Ports } from './ports.js';
import { isNear, place } from './links.js';
import { Settings } from './settings.js';
import { Agents } from './agents.js';
import { Link } from './link.js';
import { pair as keyPair } from './keys.js';

const words = {
  zh: {
    colon: '：',
    comma: '、',
    agent: {
      asks: {
        type: (a, q) => `${a} 请求在标签页“${q.what}”里输入`, close: (a, q) => `${a} 请求关闭标签页“${q.what}”`, job: (a, q) => `${a} 请求在 ${q.machine} 上启动任务“${q.what}”（断开连接后继续运行）`, run: (a, q) => `${a} 请求在 ${q.machine} 上执行命令`,
        write: (a, q) => `${a} 请求覆盖 ${q.machine} 上的文件 ${q.what}`, new: (a, q) => `${a} 请求在 ${q.machine} 上新建文件 ${q.what}`, edit: (a, q) => `${a} 请求修改 ${q.machine} 上的文件 ${q.what}`,
      },
      someone: '一个程序', from: t => `来自标签页“${t}”`, red: '这台机器标记为红色（生产机）。', allow: '允许', always: '本次运行期间对这台机器都允许', refuse: '拒绝', yes: '是', no: '否', noAnswer: '不回答', look: '查看',
      running: '命令', runs: t => `执行中 · ${t}`, all: '全部', seconds: n => `${n} 秒`, minutes: (m, s) => `${m} 分 ${String(s).padStart(2, '0')} 秒`, hours: (h, m) => `${h} 小时 ${m} 分`,
      finished: t => `完成 · ${t}`, exit: (n, t) => `退出 ${n} · ${t}`, stopped: t => `已停止 · ${t}`, stopping: '正在停止…', left: t => `不再等待 · ${t}`,
      status: '状态', by: '来自', folder: '文件夹', command: '命令', output: '输出', stop: '停止',
      scripts: '脚本', hand: '交给 agent', handTo: '交给', leftOut: n => `…（省略 ${n} 行）`, failed: n => `脚本命令“${n}”出错`, itWaits: '它在等你回答。内容已拷贝，答完后粘贴',
    },
    waiting: '在等你', others: '其他标签页', all: '标签页', here: '设备上开的', macs: 'Mac 上的', readOnly: '只能看', ms: n => `${n} ms`,
    reconnecting: '正在重新连接…', noTabs: m => `${m} 上没有打开的标签页`,
    hub: '后台', lost: '连不上', cannot: m => `连不上 ${m}`, hubOff: '后台在它上面。如果它关机了，会话已经断开，开机后要重新打开。', last: t => `上次连上：${t}`, tailscale: '这边的 Tailscale 也要开着',
    services: n => `${n} 个后台`, offline: '不在线', awayOne: m => `${m} 不在线`, awayFew: n => `${n} 个不在线`, awaySince: (m, t) => `${m} 不在线 · ${t} 起 · 回来后自动接上`, cannotAny: '连不上后台', noTabsAll: '没有打开的标签页',
    take: '接管', reopen: '重新打开', handOver: '迁移到', takenBy: m => `刚由 ${m} 接管`, cannotTake: m => `${m} 无法接管这个标签页`, reopenTitle: (t, m) => `在 ${m} 上重新打开“${t}”？`, reopenText: '正在运行的程序不会跟过去。', relogin: (from, to) => `以上是 ${from} 保管时的画面，以下由 ${to} 重新登录。`,
    addService: '添加后台…', keeps: n => `保管 ${n} 个标签页`, offSince: t => `不在线 · ${t} 起`, moveTabs: '迁移标签页…', remove: '移除后台…',
    moved: '后台换了机器', movedText: '以后用新地址打开。在那里再配对一次，主屏幕上的图标也要重新添加。', goThere: '打开新地址',
    pick: '从左边选一个标签页', gone: '这个标签页已经关闭', loading: '正在取画面…', fetching: '正在取更早的内容…', begins: '对话从这里开始', compacted: '对话在这里压缩过',
    loadingPicture: '正在取图片…', noPicture: '这张图片显示不了',
    width: '长行', fold: '在这里折行', likeMac: '和 Mac 一样', size: '字号', numbers: '行号和时间',
    start: '从左上角的列表里选一个标签页，或者点 + 新开一个', takeOut: '从这个窗口移出', right: '向右分屏', down: '向下分屏',
    find: '搜索', previous: '上一处（Shift+回车）', next: '下一处（回车）', endFind: '关闭（Esc）', nothing: '无匹配', exit: c => `退出 ${c}`, minutes: (m, s) => `${m} 分 ${s} 秒`,
    install: '想要没有地址栏的窗口：在 Chrome 或 Edge 里点地址栏右边的“安装”，以后从装好的应用打开。',
    hosts: '机器', hubs: '后台', list: '标签页列表', terminal: '终端', add: '新建标签页', rename: '重命名…', renameTitle: '标签页的名字', automatic: '留空则自动取名', again: '重新连接', copy: '复制标签页', close: '关闭标签页',
    closed: t => `已关闭“${t}”`, bringBack: '恢复', notClosed: t => `“${t}”没有关掉`, leads: '打开这个网址？', really: (said, to) => `文字写的是：${said}\n实际通向：${to}`, openIt: '打开', cancel: '取消', done: '完成', closeIt: '关闭',
    write: '输入，写好再发送', send: '发送并回车', only: '只打进去，不回车', paste: '粘贴', pasteTitle: n => `粘贴 ${n} 行文本？`, pasteText: '文本中的换行可能会被当作回车，逐行直接执行。', keyboard: '键盘', hideKeyboard: '收起键盘',
    keys: { escape: '退出', tab: 'Tab', ctrl: 'Control', shift: 'Shift', arrows: '方向键', enter: '回车', detach: '断开 tmux 会话' },
    pair: '配对这台设备', how: '在 Mac 上打开 carTerm 的 设置 ▸ 网页访问，点“配对新设备”，把那里显示的 6 位数字输入到这里。', howThere: m => `在 ${m} 上运行 carterm pair，把那里显示的 6 位数字输入到这里。装了 carTerm 的 Mac 也能给出数字：设置 ▸ 网页访问 ▸ 配对新设备。`,
    wrong: '数字不对，再看一下', none: '这组数字已经失效，请在 Mac 上再点一次“配对新设备”', noneThere: '这组数字已经失效，请再运行一次 carterm pair', failed: '没有连上，请再试一次',
    home: '想要没有地址栏的整屏画面：先点分享按钮，选“添加到主屏幕”，再从主屏幕的图标打开并配对。图标和浏览器要各配对一次。',
    locale: 'zh-CN', month: 'long', files: '文件', justNow: '刚刚', minutesAgo: n => `${n} 分钟前`, today: t => `今天 ${t}`, yesterday: t => `昨天 ${t}`,
    drafts: '没保存的改动', folder: '这个文件夹', empty: '空文件夹', onlyHidden: '只有隐藏文件', notAll: (n, all) => `只列出前 ${n} 个，一共 ${all} 个`, hidden: '显示隐藏文件', toTab: '回到标签页所在的文件夹',
    connect: h => `连接 ${h}`, retry: '再试一次', opening: '正在打开…', back: '返回', change: '修改', more: '更多', save: '保存', saving: '正在保存…', unsaved: '未保存', undo: '撤销', redo: '重做', lower: '收起键盘',
    set: '排版', plain: '原文', toStart: '到开头', toEnd: '到末尾', copyPath: '拷贝路径', showInList: '在文件列表里显示', copied: '已拷贝',
    unknown: size => `这种文件不能在这里看（${size}）`, firstPage: m => `这个浏览器最多显示第一页。在 ${m} 上装好 poppler-utils，就能看全部。`,
    fixed: { red: () => '这台机器设成了只读，文件只能看', big: size => `文件有 ${size}，在这里只能看`, encoding: () => '不是 UTF-8 编码，只能看，有些字可能不对', long: () => '有一行特别长，在这里只能看', ends: () => '换行方式不统一，在这里改会全部变掉，所以只能看', denied: () => '没有写入权限，只能看' },
    why: { connect: h => `${h} 没有连接`, away: (h, mac) => `连不上 ${mac}`, closed: h => `${h} 只能在 Mac 上连接，连上后可以在这里看它的文件`, shut: (h, mac) => `${mac} 登录不了 ${h}。要看它的文件，先在 Mac 上把它加进“能登录的机器”`, missing: () => '文件不在了', denied: () => '没有权限', none: () => '没有得到回答，请再试一次', red: () => '这台主机只能看', big: () => '文件太大', large: () => '文件太大，不能在这里显示', lost: () => '没有找到这个文件' },
    notSaved: '没有存进去', changedTitle: n => `“${n}”刚刚被改过`, changedText: (h, at) => `你打开它之后，${h} 上的这个文件又有了新内容（${at}），可能是正在运行的程序改的。`, lookNow: '先看它现在的内容', overwrite: '用我的版本覆盖',
    goneTitle: n => `“${n}”已经不在了`, goneText: '你打开它之后，它被删除或改了名字。你的改动还在。', makeAgain: '用我的内容重新建一个', theirs: '这是文件现在的内容，你的改动还留着', toMine: '回到我的改动',
    said: { lost: '已断开', blocked: '在等你', permission: '在等你许可', question: '在等你回答', auth: '在等你登录', error: '出错了', done: '已完成', working: '正在运行' },
    discard: n => `放弃对“${n}”的改动？`, discardText: '文件保持原来的样子。', throwAway: '放弃改动', goOn: '继续改', saveFirst: n => `保存对“${n}”的改动？`, dontSave: '不保存',
    git: {
      switch: '切换分支', detached: h => `没有检出分支（${h}）`, pull: (u, n) => `拉取（比 ${u} 落后 ${n} 个提交）`, push: (u, n) => `推送（比 ${u} 领先 ${n} 个提交）`, noUpstream: '这个分支没有上游，无从拉取', noBranch: '没有检出分支，无从推送', pushNew: b => `推送，并把 origin/${b} 设为上游`,
      message: '提交说明', commit: '提交', staged: n => `已暂存 ${n}`, unstaged: n => `未暂存 ${n}`, stage: '暂存', unstage: '取消暂存', stageAll: '全部暂存', unstageAll: '全部取消暂存', others: n => `还有 ${n} 个`,
      history: '提交历史', earlier: '更早的提交…', none: '还没有提交', changed: n => `改动了 ${n} 个文件`, unchanged: '没有文件改动', whole: '完整差异', copyHash: '拷贝哈希', unreadable: '读不到这次提交的详情', diff: '查看差异',
      discardIt: '丢弃改动…', discard: p => `丢弃对“${p}”的改动？`, discardText: '文件回到暂存区里的内容，没有暂存的改动无法恢复。', discardDo: '丢弃', deleteIt: '删除…', delete: p => `删除“${p}”？`, deleteText: 'git 还没有跟踪它，删除后无法恢复。', deleteDo: '删除',
      remote: '远端分支', create: '新建分支…', createTitle: '新建分支', createText: '从当前提交新建并切换过去。', name: '分支名', createDo: '新建', fetch: '抓取', showRemotes: '历史里也画远端分支',
      failed: 'git 没有完成这个操作', tooLong: '60 秒内没有完成，已停止。', silent: n => `git 以 ${n} 退出，没有说明原因。`, hint: '[回车关闭]', ended: '完成。按回车关闭。', unended: '没有成功。按回车关闭。',
      noRepository: '这里不是 git 仓库', distrusts: '这个仓库属于另一个用户，git 不肯读', noGit: m => `${m} 上没有 git`, slow: '仓库较大，读取超时',
    },
    ports: {
      title: '端口', address: '端口，或 主机:端口', open: '打开', stop: '停止', isOpen: '配对过的设备都能看', isNear: '已打开', on: h => `在 ${h} 上`, none: '没有程序在监听端口', ready: t => `${t} 可以看了`,
      bad: '写端口号，或者 主机:端口', secure: '只用 HTTPS 的程序在这里打不开', box: '这是容器里的端口，要在它发布到的那台机器上打开', many: '已经开着 16 个了，先停止几个', way: (mac, why) => `${mac} 上的 Tailscale 没有接通` + (why ? `：${why}` : ''),
    },
    sheet: {
      settings: '设置', sections: { general: '通用', look: '外观', terminal: '终端', files: '文件与 Git', keys: '快捷键', machines: '机器', services: '后台', web: '网页访问', scripts: '脚本' }, theme: '配色', language: '语言', asDevice: '跟随这台设备', devices: '配对过的设备', thisOne: '这台设备', connected: '正连着', part: '移除', pairNew: '配对新设备…', version: '版本',
      count: n => `${n} 台`, devicesOf: n => `${n} 台设备`, online: '在线', tabsOf: n => `${n} 个标签页`, status: '状态', someOwn: '某些机器另用一套', addOne: '添加…', add: '添加',
      nextTab: '下一个标签页', lastTab: '上一个标签页', nthTab: '第 1 到 9 个标签页', otherPart: '换到旁边的分屏', copyIt: '拷贝选中的文字',
      keeps: '标签页由谁保管…', keeper: n => `${n} 的标签页由谁保管`, opener: '打开它的那一台', tag: '标记颜色', keyLogin: '以后免密登录…',
      check: '检查更新', checking: '正在检查…', newest: '已是最新', isNew: v => `有新版本 ${v}`, update: '更新', updating: v => `正在更新到 ${v}…`,
      addTitle: '添加后台', found: '在 Tailscale 里找到的', url: '网址', digits: '数字', digitsHint: '“配对新设备”显示的 6 位', go: '继续', systems: { linux: 'Linux', windows: 'Windows', macOS: 'Mac' },
      notOurs: '那个网址不是 carTerm 的，或者那边的版本太旧。', unreachable: '连不上它。它开着吗？两边的 Tailscale 都连着吗？', wrongDigits: '数字不对。', noDigits: '那边没有在等：点一下“配对新设备”，用它显示的数字。',
      linked: '它已经和别的后台连在一起：先在那边把它移除，再添加到这里。', isHere: '它已经在这里了。', notAdded: '没有加上。', wasOut: m => `${m} 已被移除过，重新加入？`, rejoin: '重新加入', added: m => `已添加 ${m}`,
      removeTitle: m => `移除 ${m}`, moveTitle: m => `迁移 ${m} 的标签页`, ownTabs: '它自己的终端', staysThere: '保留在它上面', endsThere: '关机后结束', goOn: '连着别的机器 · 程序接着跑', again: '连着别的机器 · 要重新登录', moveTo: '迁移到', notKept: '不保留', keepsNone: '它现在没有保管标签页。',
      itsDevices: '经它加入的设备', along: '同时移除', removeDo: '移除', moveDo: '迁移', notRemoved: '没有移除成功。', more: n => `还有 ${n} 个`,
      stopIt: '停止并移除后台…', stopTitle: m => `停止并移除 ${m} 上的后台？`, stopText: n => (n ? `${n} 个会话会结束。` : '') + '机器列表和设置留在那台机器上。', stopDo: '停止并移除', stopped: '后台已移除', stoppedText: m => `要再用，在 ${m} 上重新安装。`,
      partTitle: n => `移除“${n}”？`, partText: '它要重新配对才能再打开。', partMe: '这是你正在用的设备，移除后要重新配对。',
      openThere: '在新设备的浏览器里打开', enterThere: '输入这 6 位数字', fiveMinutes: '5 分钟内有效', noWay: '后台那台机器上还没有打开 Tailscale。打开以后，在新设备的浏览器里输入这 6 位数字。',
      addMachine: '添加机器', addEither: '添加机器或后台…', connect: '连接', settingsOf: '设置…', address: '地址', noAddress: '先填地址', name: '名称', nameHint: '不填就用地址', color: '颜色', colors: { auto: '自动', red: '红', orange: '橙', yellow: '黄', green: '绿', blue: '蓝', purple: '紫' }, ifNeeded: '可选',
      others: '备用地址', othersHint: '用空格分开', through: '经过', direct: '不经跳板机', pick: '选择', command: '命令', shell: '登录 shell', noTmux: '不用', port: '端口', user: '用户', userHint: '默认', proxy: '代理', onMac: '在 Mac 上改', lang: '语言', noLang: '不设置',
      pages: { reach: '连接', look: '外观', start: '启动' }, asPage: '跟随网页', ofConfig: m => `地址在 ${m} 的 ~/.ssh/config 里。`,
      red: '红色主机在网页上只读。', redMac: '红色主机在网页上只读，取消要在 Mac 上。', locked: '红色的机器在 Mac 上改。', noRed: n => `“${n}”不再是红色？`, noRedText: '网页上就能在它上面打字、改文件了。', noRedDo: '改掉',
      dropIt: '删除机器…', drop: n => `删除机器“${n}”？`, dropText: '开着的标签页不受影响。', dropDo: '删除',
      toAllow: n => `${n} 个待允许`, noScripts: '没有脚本', noSave: { large: '太长', taken: '已经有这个文件', changed: '这个文件在别处改过了', name: '文件名要以 .lua 结尾，不能有 / 等符号' }, newScript: '新建脚本…', output: '输出', noOutput: '还没有输出', allow: '允许', dropScript: '删除脚本…', noScript: f => `删除“${f}”？`, noScriptText: '其他后台上的也一起删除。',
      firstScript: 'local c = require "carterm"\n\n-- 菜单里多一条命令\nc.command("新命令", function(tab)\n  c.notify(tab and tab.name or c.here().machine)\nend)\n',
      themes: { carterm: '自动', 'carterm-dark': 'carTerm 深色', 'carterm-light': 'carTerm 浅色' },
      noPassword: h => `以后登录 ${h} 不用密码？`, no: '不用', good: '好', nowKey: h => `以后登录 ${h} 不用密码了`,
      why: { closed: m => `先在 ${m} 上打开 carTerm`, none: () => '没有得到回答，请再试一次', away: m => `连不上 ${m}` },
    },
  },
  en: {
    colon: ': ',
    comma: ', ',
    agent: {
      asks: {
        type: (a, q) => `${a} wants to type in the tab “${q.what}”`, close: (a, q) => `${a} wants to close the tab “${q.what}”`, job: (a, q) => `${a} wants to start the job “${q.what}” on ${q.machine} (it goes on without a connection)`, run: (a, q) => `${a} wants to run a command on ${q.machine}`,
        write: (a, q) => `${a} wants to overwrite a file on ${q.machine}: ${q.what}`, new: (a, q) => `${a} wants to create a file on ${q.machine}: ${q.what}`, edit: (a, q) => `${a} wants to change a file on ${q.machine}: ${q.what}`,
      },
      someone: 'A program', from: t => `From the tab “${t}”`, red: 'This machine is tagged red (production).', allow: 'Allow', always: 'Allow for this machine until the service ends', refuse: 'Don’t allow', yes: 'Yes', no: 'No', noAnswer: 'No answer', look: 'Show',
      running: 'Commands', runs: t => `Running · ${t}`, all: 'All', seconds: n => `${n} s`, minutes: (m, s) => `${m} min ${String(s).padStart(2, '0')} s`, hours: (h, m) => `${h} h ${m} min`,
      finished: t => `Done · ${t}`, exit: (n, t) => `Exit ${n} · ${t}`, stopped: t => `Stopped · ${t}`, stopping: 'Stopping…', left: t => `No longer waited for · ${t}`,
      status: 'Status', by: 'From', folder: 'Folder', command: 'Command', output: 'Output', stop: 'Stop',
      scripts: 'Scripts', hand: 'Give to Agent', handTo: 'Give to', leftOut: n => `… (${n} lines left out)`, failed: n => `The script command “${n}” has failed`, itWaits: 'It is waiting for your answer. The text is copied: paste it afterwards',
    },
    waiting: 'Waiting for you', others: 'Other tabs', all: 'Tabs', here: 'Opened on a device', macs: 'On the Mac', readOnly: 'view only', ms: n => `${n} ms`,
    reconnecting: 'Reconnecting…', noTabs: m => `No tabs are open on ${m}`,
    hub: 'Service', lost: 'Unreachable', cannot: m => `${m} cannot be reached`, hubOff: 'The service runs on it. If it was shut down, the sessions have ended and must be opened again once it is on.', last: t => `Last reached: ${t}`, tailscale: 'Tailscale must be on here as well',
    services: n => `${n} services`, offline: 'Offline', awayOne: m => `${m} is offline`, awayFew: n => `${n} offline`, awaySince: (m, t) => `${m} is offline · since ${t} · comes back by itself`, cannotAny: 'No service can be reached', noTabsAll: 'No tabs are open',
    take: 'Take over', reopen: 'Open again', handOver: 'Move to', takenBy: m => `Just taken over by ${m}`, cannotTake: m => `${m} cannot take this tab`, reopenTitle: (t, m) => `Open “${t}” again on ${m}?`, reopenText: 'A program that is running there does not come along.', relogin: (from, to) => `Above: as ${from} had it. Below: a new login by ${to}.`,
    addService: 'Add a Service…', keeps: n => `keeps ${n} ${n === 1 ? 'tab' : 'tabs'}`, offSince: t => `Offline since ${t}`, moveTabs: 'Move Tabs…', remove: 'Remove Service…',
    moved: 'The service has moved', movedText: 'From now on, open it at its new address. Pair again there, and add the icon to the Home Screen again.', goThere: 'Open the new address',
    pick: 'Choose a tab on the left', gone: 'This tab has been closed', loading: 'Getting the screen…', fetching: 'Getting what came before…', begins: 'The conversation begins here', compacted: 'The conversation was compacted here',
    loadingPicture: 'Getting the picture…', noPicture: 'This picture cannot be shown',
    width: 'Long lines', fold: 'Fold them here', likeMac: 'Same as on the Mac', size: 'Text size', numbers: 'Line numbers and times',
    start: 'Choose a tab from the list at the top left, or click + for a new one', takeOut: 'Remove from this window', right: 'Split right', down: 'Split down',
    find: 'Find', previous: 'Previous (Shift+Return)', next: 'Next (Return)', endFind: 'Close (Esc)', nothing: 'No matches', exit: c => `exit ${c}`, minutes: (m, s) => `${m} min ${s} s`,
    install: 'For a window without the address bar: in Chrome or Edge, click “Install” at the right end of the address bar, then open the installed app.',
    hosts: 'Machines', hubs: 'Services', list: 'List of tabs', terminal: 'Terminal', add: 'New tab', rename: 'Rename…', renameTitle: 'Name of the tab', automatic: 'Empty: named automatically', again: 'Reconnect', copy: 'Duplicate tab', close: 'Close tab',
    closed: t => `“${t}” closed`, bringBack: 'Reopen', notClosed: t => `“${t}” was not closed`, leads: 'Open this address?', really: (said, to) => `The text says: ${said}\nIt leads to: ${to}`, openIt: 'Open', cancel: 'Cancel', done: 'Done', closeIt: 'Close',
    write: 'Write here, then send', send: 'Send, with Return', only: 'Type it, without Return', paste: 'Paste', pasteTitle: n => `Paste ${n} ${n === 1 ? 'line' : 'lines'} of text?`, pasteText: 'Each line break may act as Return, and the lines may run one by one.', keyboard: 'Keyboard', hideKeyboard: 'Hide keyboard',
    keys: { escape: 'Escape', tab: 'Tab', ctrl: 'Control', shift: 'Shift', arrows: 'Arrow keys', enter: 'Return', detach: 'Detach tmux Session' },
    pair: 'Pair this device', how: 'On the Mac, open carTerm’s Settings ▸ Web Access, click “Pair New Device”, and enter the 6 digits shown there.', howThere: m => `On ${m}, run carterm pair and enter the 6 digits shown there. A Mac with carTerm has them too: Settings ▸ Web Access ▸ Pair New Device.`,
    wrong: 'Those are not the digits', none: 'These digits are no longer valid: click “Pair New Device” on the Mac again', noneThere: 'These digits are no longer valid: run carterm pair again', failed: 'It could not be reached; try again',
    home: 'For a full screen without the address bar: tap Share, choose “Add to Home Screen”, then open and pair from the icon. The icon and the browser are paired separately.',
    locale: 'en', month: 'short', files: 'Files', justNow: 'just now', minutesAgo: n => `${n} min ago`, today: t => `today ${t}`, yesterday: t => `yesterday ${t}`,
    drafts: 'Unsaved changes', folder: 'This folder', empty: 'Empty folder', onlyHidden: 'Only hidden files', notAll: (n, all) => `The first ${n} of ${all}`, hidden: 'Show hidden files', toTab: 'Back to the tab’s folder',
    connect: h => `Connect ${h}`, retry: 'Try again', opening: 'Opening…', back: 'Back', change: 'Edit', more: 'More', save: 'Save', saving: 'Saving…', unsaved: 'Not saved', undo: 'Undo', redo: 'Redo', lower: 'Hide keyboard',
    set: 'Typeset', plain: 'Source', toStart: 'Go to the beginning', toEnd: 'Go to the end', copyPath: 'Copy path', showInList: 'Show in the list of files', copied: 'Copied',
    unknown: size => `This kind of file cannot be shown here (${size})`, firstPage: m => `This browser shows no more than the first page. With poppler-utils installed on ${m}, all of them can be seen.`,
    fixed: { red: () => 'This host is set to view only in carTerm: its files can only be read', big: size => `The file has ${size} and can only be read here`, encoding: () => 'Not UTF-8: it can only be read, and some characters may be wrong', long: () => 'One line is very long: it can only be read here', ends: () => 'Its line endings are mixed, and editing it here would change them all: it can only be read', denied: () => 'You may not write to it: it can only be read' },
    why: { connect: h => `${h} is not connected`, away: (h, mac) => `${mac} cannot be reached`, closed: h => `${h} can only be connected on the Mac; its files can be read here after that`, shut: (h, mac) => `${mac} cannot log in to ${h}. To see its files, add it to “Machines It Can Log In To” on the Mac first`, missing: () => 'The file is no longer there', denied: () => 'Permission denied', none: () => 'No answer; try again', red: () => 'This host is view only', big: () => 'The file is too large', large: () => 'The file is too large to be shown here', lost: () => 'No such file was found' },
    notSaved: 'It was not saved', changedTitle: n => `“${n}” has just been changed`, changedText: (h, at) => `Since you opened it, this file on ${h} has new contents (${at}), perhaps from a program that is running.`, lookNow: 'See what is in it now', overwrite: 'Replace it with my version',
    goneTitle: n => `“${n}” is no longer there`, goneText: 'Since you opened it, it was deleted or renamed. Your changes are still here.', makeAgain: 'Create it again with my text', theirs: 'This is what the file has now; your changes are kept', toMine: 'Back to my changes',
    said: { lost: 'Disconnected', blocked: 'Waiting for you', permission: 'Waiting for your permission', question: 'Waiting for your answer', auth: 'Waiting for you to log in', error: 'Failed', done: 'Done', working: 'Working' },
    discard: n => `Discard your changes to “${n}”?`, discardText: 'The file stays as it was.', throwAway: 'Discard', goOn: 'Keep editing', saveFirst: n => `Save your changes to “${n}”?`, dontSave: 'Don’t save',
    git: {
      switch: 'Switch branch', detached: h => `No branch (${h})`, pull: (u, n) => `Pull (${n} behind ${u})`, push: (u, n) => `Push (${n} ahead of ${u})`, noUpstream: 'This branch has no upstream to pull from', noBranch: 'No branch is checked out to push', pushNew: b => `Push, and set origin/${b} as the upstream`,
      message: 'Commit message', commit: 'Commit', staged: n => `Staged ${n}`, unstaged: n => `Changes ${n}`, stage: 'Stage', unstage: 'Unstage', stageAll: 'Stage All', unstageAll: 'Unstage All', others: n => `${n} more`,
      history: 'History', earlier: 'Earlier commits…', none: 'No commits yet', changed: n => `${n} ${n === 1 ? 'file' : 'files'} changed`, unchanged: 'No files changed', whole: 'Full Diff', copyHash: 'Copy hash', unreadable: 'This commit cannot be read', diff: 'View Diff',
      discardIt: 'Discard Changes…', discard: p => `Discard the changes to “${p}”?`, discardText: 'The file goes back to what is staged. Changes that were not staged cannot be recovered.', discardDo: 'Discard', deleteIt: 'Delete…', delete: p => `Delete “${p}”?`, deleteText: 'Git does not track it: it cannot be recovered.', deleteDo: 'Delete',
      remote: 'Remote branches', create: 'New Branch…', createTitle: 'New branch', createText: 'Made from the current commit, and switched to.', name: 'Name of the branch', createDo: 'Create', fetch: 'Fetch', showRemotes: 'Remote branches in the history',
      failed: 'Git did not finish this', tooLong: 'It was stopped after 60 seconds.', silent: n => `Git ended with ${n} and gave no reason.`, hint: '[Return closes]', ended: 'Done. Return closes.', unended: 'It did not work. Return closes.',
      noRepository: 'Not a git repository', distrusts: 'This repository belongs to another user, and git does not read it', noGit: m => `There is no git on ${m}`, slow: 'This repository is large, and reading it took too long',
    },
    ports: {
      title: 'Ports', address: 'Port, or host:port', open: 'Open', stop: 'Stop', isOpen: 'Open to paired devices', isNear: 'Opened', on: h => `On ${h}`, none: 'No program is listening on a port', ready: t => `${t} can be seen now`,
      bad: 'Enter a port, or host:port', secure: 'Programs that only speak HTTPS cannot be opened here', box: 'This port is inside a container: open it on the machine it is published to', many: '16 are open already; stop some first', way: (mac, why) => `Tailscale on ${mac} did not make the connection` + (why ? `: ${why}` : ''),
    },
    sheet: {
      settings: 'Settings', sections: { general: 'General', look: 'Appearance', terminal: 'Terminal', files: 'Files & Git', keys: 'Shortcuts', machines: 'Machines', services: 'Services', web: 'Web Access', scripts: 'Scripts' }, theme: 'Colors', language: 'Language', asDevice: 'Same as this device', devices: 'Paired devices', thisOne: 'This device', connected: 'Connected', part: 'Remove', pairNew: 'Pair a new device…', version: 'Version',
      count: n => `${n}`, devicesOf: n => `${n} ${n === 1 ? 'device' : 'devices'}`, online: 'Online', tabsOf: n => `${n} ${n === 1 ? 'tab' : 'tabs'}`, status: 'Status', someOwn: 'A Different Look for Some Machines', addOne: 'Add…', add: 'Add',
      nextTab: 'Next tab', lastTab: 'Previous tab', nthTab: 'Tab 1 to 9', otherPart: 'Go to the split beside', copyIt: 'Copy the selected text',
      keeps: 'Who Keeps Its Tabs…', keeper: n => `Who keeps the tabs of ${n}`, opener: 'Whoever Opens Them', tag: 'Color Tag', keyLogin: 'Log In Without a Password…',
      check: 'Check for updates', checking: 'Checking…', newest: 'Up to date', isNew: v => `${v} is available`, update: 'Update', updating: v => `Updating to ${v}…`,
      addTitle: 'Add a Service', found: 'Found in Tailscale', url: 'Address', digits: 'Digits', digitsHint: '6 digits from “Pair a New Device”', go: 'Continue', systems: { linux: 'Linux', windows: 'Windows', macOS: 'Mac' },
      notOurs: 'That address is not carTerm’s, or the version there is too old.', unreachable: 'It cannot be reached. Is it on? Is Tailscale connected on both sides?', wrongDigits: 'Those are not the digits.', noDigits: 'Nothing is waiting there: click “Pair a New Device” and use the digits it shows.',
      linked: 'It is linked with other services already: remove it there first, then add it here.', isHere: 'It is here already.', notAdded: 'It was not added.', wasOut: m => `${m} was removed before. Add it again?`, rejoin: 'Add It Again', added: m => `${m} was added`,
      removeTitle: m => `Remove ${m}`, moveTitle: m => `Move the Tabs of ${m}`, ownTabs: 'Its own terminals', staysThere: 'Stay on it', endsThere: 'End when it shuts down', goOn: 'On other machines · programs go on', again: 'On other machines · new login', moveTo: 'Move to', notKept: 'Not kept', keepsNone: 'It keeps no tabs now.',
      itsDevices: 'Devices that joined through it', along: 'Remove as well', removeDo: 'Remove', moveDo: 'Move', notRemoved: 'It was not removed.', more: n => `${n} more`,
      stopIt: 'Stop and remove the service…', stopTitle: m => `Stop and remove the service on ${m}?`, stopText: n => (n ? `${n} ${n === 1 ? 'session' : 'sessions'} will end. ` : '') + 'The machines and settings stay on that computer.', stopDo: 'Stop and Remove', stopped: 'The service has been removed', stoppedText: m => `To use it again, install it on ${m} once more.`,
      partTitle: n => `Remove “${n}”?`, partText: 'It must be paired again to come back.', partMe: 'This is the device you are using. It must be paired again afterwards.',
      openThere: 'In the browser of the new device, open', enterThere: 'and enter these 6 digits', fiveMinutes: 'Valid for 5 minutes', noWay: 'Tailscale is not on yet on the machine with the service. Once it is, enter these 6 digits in the browser of the new device.',
      addMachine: 'Add a Machine', addEither: 'Add a Machine or Service…', connect: 'Connect', settingsOf: 'Settings…', address: 'Address', noAddress: 'Enter an address first', name: 'Name', nameHint: 'Empty: the address', color: 'Color', colors: { auto: 'Automatic', red: 'Red', orange: 'Orange', yellow: 'Yellow', green: 'Green', blue: 'Blue', purple: 'Purple' }, ifNeeded: 'Optional',
      others: 'Others', othersHint: 'Separated by spaces', through: 'Through', direct: 'No jump host', pick: 'Choose', command: 'Command', shell: 'Login shell', noTmux: 'Not used', port: 'Port', user: 'User', userHint: 'Default', proxy: 'Proxy', onMac: 'Changed on the Mac', lang: 'Language', noLang: 'Not set',
      pages: { reach: 'Connection', look: 'Appearance', start: 'Startup' }, asPage: 'Same as the page', ofConfig: m => `Its address is in ~/.ssh/config on ${m}.`,
      red: 'Red machines are view only on the page.', redMac: 'Red machines are view only on the page. Only the Mac can change that back.', locked: 'Red machines are changed on the Mac.', noRed: n => `“${n}” no longer red?`, noRedText: 'The page can then type in it and change its files.', noRedDo: 'Change',
      dropIt: 'Delete Machine…', drop: n => `Delete the machine “${n}”?`, dropText: 'Its open tabs stay.', dropDo: 'Delete',
      toAllow: n => `${n} to allow`, noScripts: 'No scripts', noSave: { large: 'It is too long', taken: 'There is a file of this name already', changed: 'This file was changed elsewhere', name: 'Its name has to end with .lua, without / and the like' }, newScript: 'New script…', output: 'Output', noOutput: 'No output yet', allow: 'Allow', dropScript: 'Delete Script…', noScript: f => `Delete “${f}”?`, noScriptText: 'It is deleted on the other services too.',
      firstScript: 'local c = require "carterm"\n\n-- One more command in the menu\nc.command("New Command", function(tab)\n  c.notify(tab and tab.name or c.here().machine)\nend)\n',
      themes: { carterm: 'Automatic', 'carterm-dark': 'carTerm Dark', 'carterm-light': 'carTerm Light' },
      noPassword: h => `Log in to ${h} without a password from now on?`, no: 'No', good: 'Yes', nowKey: h => `${h} no longer asks for a password`,
      why: { closed: m => `Open carTerm on ${m} first`, none: () => 'No answer; try again', away: m => `${m} cannot be reached` },
    },
  },
};
let W;
// As this device has it, else as the Mac says, else as the browser is.
const speak = lang => { const l = (kept.get('lang', '') || lang || navigator.language).slice(0, 2) === 'zh' ? 'zh' : 'en'; W = words[l]; document.documentElement.lang = l === 'zh' ? 'zh-CN' : 'en'; };

const $ = id => document.getElementById(id);
const el = (tag, name, text) => { const e = document.createElement(tag); if (name) e.className = name; if (text != null) e.textContent = text; return e; };
const svg = (box, name, ...shapes) => {
  const make = (tag, a) => { const e = document.createElementNS('http://www.w3.org/2000/svg', tag); for (const k in a) e.setAttribute(k, a[k]); return e; };
  const s = make('svg', { viewBox: box, class: name });
  s.append(...shapes.map(([tag, a]) => make(tag, a)));
  return s;
};

const wide = matchMedia('(min-width: 700px) and (min-height: 500px)');
const short = Math.min(screen.width, screen.height), phone = short < 600;
// A tablet held upright: too narrow for the list and a terminal beside each other.
const upright = matchMedia('(min-width: 700px) and (max-width: 999px) and (min-height: 500px)');
const kept = {
  get(k, or) { try { return JSON.parse(localStorage.getItem(k)) ?? or; } catch { return or; } },
  set(k, v) { try { localStorage.setItem(k, JSON.stringify(v)); } catch { /* a private window */ } },
};

speak('');

// At `localhost`, where a cookie would go to other users' pages too: what it was given (§23.12).
let key = kept.get('key', '');
const atHome = /^(localhost|127\.[\d.]+|\[::1\])$/.test(location.hostname);
// What the services of the network know this device by (§23.14): a key that stays in this
// browser, and a name of its own making. Where a browser keeps no key, the page has the service
// that it is from, as before.
let itsKey = null;
const myKey = () => (itsKey ??= keyPair().catch(() => null));
const device = (() => {
  let d = kept.get('id', '');
  if (!/^[0-9a-f-]{36}$/i.test(d)) kept.set('id', d = crypto.randomUUID?.() ?? '10000000-1000-4000-8000-100000000000'.replace(/[018]/g, c => (+c ^ crypto.getRandomValues(new Uint8Array(1))[0] & 15 >> +c / 4).toString(16)));
  return d;
})();

if (computer) Screen.high = 1.32;
// pane: the terminal that is typed in; on a phone and a tablet the only one.
let pane = null;

// MARK: The services (§23.14)

// home: the one that this page is from. links: the others of its network, by their ids. The page
// has a line of its own to each, and each says which tabs it keeps. With one service alone
// everything is as it was before there were several.
const links = new Map();
const home = new Link({ heard, bytes, hello, changed, lost: lostLine, stranger: (l, s) => refused(s), secret: () => key, own: myKey, records: () => network?.mine ?? [] });
// What that one says of the network; kept for a page that comes up while it is away.
let network = kept.get('members', null);
Object.assign(home, { mac: kept.get('mac', ''), mark: kept.get('mark', null), id: network?.id ?? '' });
const all = () => [home, ...links.values()], several = () => links.size > 0;
const called = l => l.mac || l.name || 'carTerm';
// How a service is drawn: as the list of members has it, "shape colour colour-by-day".
const drawn = s => { const [shape, color, light] = (s ?? '').split(' '); return shape ? { shape, color, ...(light && { light }) } : null; };
const markOf = l => l.mark ?? drawn(network?.services?.find(s => s.id === l.id)?.mark) ?? {};
// What is known of the network: by the service that this page is from, or by another while that is away.
const net = () => (home.online && home.net) || all().find(l => l.online && l.net)?.net || home.net || network;
// A service is away: it has not answered for a while, does not let this device in, or was not
// there for the others either.
const isAway = l => !l.online && (l.lost || !!l.why || (!l.told && net()?.known?.[l.id]?.here === false));
// born: tabs just opened, of which no list has told yet.
const born = new Map();
const serviceOf = t => (t.of ? links.get(t.of) ?? null : home);
const linkOf = id => { const t = id ? state.tabs.find(t => t.id === id) : null; return t ? serviceOf(t) : born.get(id) ?? null; };
// main: where a new tab goes: the service that this page is from, while it is there.
// cur: the one that is looked at, with the tab in front; what is beside the terminals goes by it.
const main = () => (home.online ? home : all().find(l => l.online) ?? home);
const cur = () => linkOf(pane?.id) ?? linkOf(state.last) ?? main();
// side: the one that the files, git and the ports are of: the same, or another that was chosen
// there, until another tab is looked at (§23.15).
let aside = null;
const side = () => (aside && aside.tab === state.last && all().includes(aside.link) ? aside.link : cur());

const state = {
  // All the tabs there are, each with the service that keeps it (`of`: its id, '' for the one
  // that this page is from).
  tabs: [],
  // Of the service that the files are of: its machines, the name and the sign of its own, whether
  // all of its tabs are alike (a server), and whether it answers.
  get hosts() { return side().hosts; }, get mac() { return side().mac; }, get mark() { return side().mark; }, get server() { return side().server; },
  get online() { return side().online; }, get lost() { return side().lost; }, get latency() { return side().latency; },
  // Lines longer than this screen: folded, or all as on the Mac, in small letters (§21.4).
  view: kept.get('view', 'fold'), size: kept.get('size', computer ? 13 : phone ? 12 : short < 800 ? 16 : 15),  // A point is smaller on an iPad mini.
  // The times and the numbers beside the lines, on a computer (§22.10).
  numbers: kept.get('numbers', true),
  // The list on a tablet: beside the terminal, as it was left; upright, and on a computer, over it, only to choose.
  beside: kept.get('list', true), over: false,
  // The tabs in this device's own order, by their ids (§21.9); the one whose menu is open.
  order: kept.get('order', []), held: null,
  // Of single tabs: what was chosen for a full-screen program; the size of text it was given by
  // two fingers.
  views: new Map(), zooms: new Map(),
  // What the list shows: the tabs, the files, git or ports; the tab that was looked at last (§22.11).
  side: kept.get('side', 'tabs'), last: null,
};
// The first time on a computer the list is open beside the terminal, until it is shut or a tab is
// chosen in it: what there is, and where the settings are (§23.15).
let greets = computer && !kept.get('desk', null);
if (computer) state.over = greets || (state.side !== 'tabs' && kept.get('docked', false));

// renewing: the service is becoming a new version, and this page with it. itsLang: what the service speaks.
// renewed: it has, and what was open is opened again.
let renewing = false, itsLang = '', renewed = (() => { try { const r = sessionStorage.getItem('renewed'); sessionStorage.removeItem('renewed'); return !!r; } catch { return false; } })();
let away = 0, keyboard = null, agents = null;
// What is said to a service. About a terminal: to the one that its tab is with. About a tab: to
// the one that keeps it. A new tab is opened by `main`; one that goes with what is looked at (a
// machine of its list, a repository), by that one.
function say(m, to) {
  // How a new tab answers the programs in it: in this device's colours. `light`: for a service of before.
  if (m.t === 'new') Object.assign(m, { theme: themeFor(m.host ?? state.tabs.find(t => t.id === m.like)?.host).id, light: day.matches });
  const p = to || m.stream == null ? null : panes().find(p => p.stream === m.stream);
  if (p && m.t === 'open') { p.at = linkOf(m.tab); p.left = null; }
  const l = to ?? (m.stream != null ? p?.at : m.tab || m.like ? linkOf(m.tab ?? m.like) : m.t === 'new' && !m.git && !m.host ? main() : side());
  return !!l && l.say(m);
}

// MARK: The terminals

const page = {
  computer, phone, kept, state, layout: { get: () => kept.get('desk', {}), set: v => kept.set('desk', v) }, say, room, show, coming: () => coming(), words: () => W, colors: t => themeFor(t?.host).colors.terminal, tab: id => (id?.startsWith('file:') ? docs.get(id) ?? (page.open ? docOf(placeOf(id)) : { id, title: nameOf(placeOf(id).path), file: true, loose: true }) : state.tabs.find(t => t.id === id)),
  drawn: p => { if (p === pane) keyboard.place(); },
  // What only the window of a computer needs.
  front: p => { pane = p; keyboard?.to(p.screen); }, take: () => keyboard.take(), list: showList, listed: () => state.over,
  docked: () => state.over && (greets || state.side !== 'tabs'), forget: id => { docs.get(id)?.end(); docs.delete(id); filed.set(id, null); },
  sign, end: t => signs(t), menu: tabMenu, close, reconnect: t => say({ t: 'reconnect', tab: t.id }),
  settings: () => setup.settings(), scripts: { any: () => !!agents?.commands().length, open: e => runs(e) }, add: (like, r) => say({ t: 'new', like, ...(r ?? room(pane)) }),
  icons: {
    side: () => svg('0 0 16 13', '', ['rect', { x: .8, y: .8, width: 14.4, height: 11.4, rx: 2.2 }], ['path', { d: 'M6 .8v11.4M2.8 3.6h1.4M2.8 5.8h1.4' }]),
    gear: () => $('gear').firstElementChild.cloneNode(true), scripts: () => $('scripts').firstElementChild.cloneNode(true),
    plus: () => svg('0 0 11 11', '', ['path', { d: 'M5.5 .5v10M.5 5.5h10' }]), shut: () => svg('0 0 10 10', '', ['path', { d: 'M1 1l8 8M9 1 1 9' }]),
  },
};
$('app').classList.toggle('desk', computer);
// The open files of a computer, by their ids; of a phone or a tablet, one over the other.
const docs = new Map(), stack = [];
const desk = computer ? new Desk(page, $('desk'), $('stage')) : null;
pane ??= new Pane($('stage'), page);
// With no tabs there, over the whole window.
if (desk) $('view').append($('lost'));
const panes = () => desk?.panes ?? [pane], tab = () => pane.tab;
const typing = new Typing({
  // For the tab on the screen; the view goes to where it is typed.
  say: m => { pane.screen.follow(); return say({ stream: pane.stream, ...m }); },
  words: () => W, wide, lost: () => pane.at?.cut(), moved: () => pane.screen.later(), risen: () => keyboard.gone(),
});
keyboard = new Keyboard({
  screen: pane.screen, kept: kept, key: k => typing.say({ t: 'key', key: k }), text: t => typing.direct(t), paste: pasted,
  may: () => { const t = tab(); return !!t && !t.readOnly && !t.over && !front() && !$('app').hidden && !document.querySelector('dialog[open]'); },
});
// As on the Mac (§23.15): a program that knows a paste from typing takes it as it is; any other
// would run each line as it comes.
async function pasted(t) {
  const id = pane.id, lines = t.replace(/(\r\n|\r|\n)$/, '').split(/\r\n|\r|\n/).length;
  const asks = t.includes('\x1b[201~') || (/[\r\n]/.test(t) && !pane.screen.term?.modes.bracketedPasteMode);
  if (asks && await ask({ title: W.pasteTitle(lines), text: W.pasteText, sample: t.slice(0, 4000), ok: W.paste }) === null) return;
  if (pane.id === id) typing.direct(t);
}
// Safari enlarges the whole page otherwise, whatever the style sheet says.
document.addEventListener('gesturestart', e => e.preventDefault());
setInterval(() => { if (!document.hidden) for (const p of panes()) if (p.id && p.at?.online) { p.talk.look(); p.lay(); } }, 500);

// MARK: The connection

// The terminal that a stream of a service is for.
const of = (stream, l) => panes().find(p => p.stream === stream && p.at === l);
function bytes(l, b, there) { return of(b[1], l)?.bytes(b, there); }
// It answers again, or is away for longer.
function changed(l) {
  merge(); settle(); show(); agents.ask();
  for (const d of opened()) if (d.link === l) d.draw();
}

function renew() { try { sessionStorage.setItem('renewed', '1'); } catch { /* it only is not shown again */ } location.reload(); }
// The first thing said on a line: the service goes on where this page was, or does not know it any more.
function hello(l, m) {
  l.peer = m.peer;
  if (renewing && l.home) return renew();
  const its = panes().filter(p => p.at === l);
  if (!m.resumed) {
    l.got = 0; l.life++;
    agents.gone(l);
    if (pane.at === l) typing.cut();
    for (const p of its) p.again();
    return askAgain(l);
  }
  // What was said just before the line was cut may not have arrived.
  for (const p of its) p.resume(m.opens);
  for (const n of m.opens) if (!of(n, l)) l.say({ t: 'close', stream: n });
  l.settled = l.number;
  askAgain(l);
}
// What a service is asked (§22.11): about a tab, the one that keeps it; else the one that the files are of.
const question = (m, patience, once) => ((m.tab && linkOf(m.tab)) || side()).question(m, patience, once);
function askAgain(l) {
  l.askAgain();
  for (const d of opened()) if (d.link === l) { d.flush(true); d.draw(); }
  files.look();
}
// Typed, and nobody has said that it arrived: known when the line is there again, or it takes too long.
let losing = 0;
function lostLine(l) { if (pane?.at !== l) return; clearTimeout(losing); losing = setTimeout(() => { if (!l.online) typing.cut(); }, 3000); }

function heard(l, m, life) {
  // In their order with the bytes.
  const then = act => { l.order = l.order.then(() => { const p = life === l.life && of(m.stream, l); if (p) act(p); }); };
  if (agents.heard(l, m)) return;
  switch (m.t) {
    case 'tabs':
      // A service by itself says it in no language.
      for (const t of m.tabs) { born.delete(t.id); for (const k of ['words', 'broken']) if (t[k]) t[k] = W.said[t[k]] ?? t[k]; }
      Object.assign(l, { tabs: m.tabs, hosts: m.hosts ?? [], mac: m.mac, mark: l.home ? m.mark : m.mark ?? l.mark, server: !!m.server, told: true });
      if (l.home) { kept.set('mac', m.mac); kept.set('mark', m.mark); }
      merge();
      paintAll();
      $('app').hidden = false; $('pair').hidden = true;
      if (!first) { first = performance.now(); setTimeout(() => { settle(); show(); }, 3100); }
      settle();
      show();
      for (const p of panes()) p.lay();
      if (renewed && l.home) { renewed = false; setup.settings(); }
      if (state.held && ![...state.tabs, ...home.hosts].some(t => (t.id ?? t.name) === state.held) && !all().some(l => called(l) === state.held)) showMenu(false);
      break;
    case 'members': { l.net = m; m.at = Date.now(); const out = l.home ? joined(m) : []; merge(); out.forEach(left); settle(); show(); break; }
    case 'screen': then(p => { p.picture = m; }); break;
    case 'commands': then(p => p.commands(m)); break;
    case 'gone': gone(l, m.stream); break;
    case 'opened': born.set(m.tab, l); if (asked && performance.now() - asked.at < 20000) { asked.act(m.tab); if (!desk) { passed(m.tab); passing = { id: m.tab, ends: asked.ends }; } asked = null; } if (desk) { if (!greets) tuck(); desk.opened(m.tab, m.stream); keyboard.take(); } else choose(m.tab); break;
    case 'doors': l.doors = m; if (l === side()) ports.told(m); break;
    case 'git': case 'ports': case 'port': case 'folder': case 'file': case 'saved': case 'machine': case 'keep': case 'drop': case 'settings': case 'set': case 'take': case 'admit': case 'records': case 'expel': case 'near': case 'work': case 'script': case 'agents': l.answer(m); break;
    case 'past': for (const p of panes()) if (p.at === l) p.talk.heard(m); break;
    case 'typed': typing.answered(m.n, m.ok); break;
    // After all that this page had missed.
    case 'pong': if (l.settled && m.n >= l.settled) { l.settled = 0; if (pane.at === l) typing.cut(); } if (m.n === l.number) { kept.set(l.home ? 'seen' : 'seen@' + l.id, Math.round(Date.now() / 1000)); l.latency = Math.round(performance.now() - l.sent); showLatency(); } break;
  }
}

// The tabs closed here: gone from the list, though their programs still run.
const closing = new Map();
// A tab for a diff: asked for just now, and on its way; and the one that a phone or a tablet
// shows, which ends when another is shown: at once, or (`ends`) if one of these is its last line.
let asked = null, passing = null;
function passed(id) {
  if (!passing || passing.id === id) return;
  if (!passing.ends || passing.ends.some(t => pane.stage.querySelector('.sheet')?.textContent.trimEnd().endsWith(t))) say({ t: 'shut', tab: passing.id });
  passing = null;
}

// MARK: The network (§23.14)

// The service that this page is from says who is in the network: the page has a line to each of
// the others. old: as it was kept, before that one has said anything; then nothing is connected
// yet. What it gives back are the lines to those that are no members any more.
function joined(m, old) {
  if (!old) {
    Object.assign(home, { id: m.id ?? '', key: m.key ?? '' });
    network = m.standing === 'member' && m.id ? { id: m.id, services: m.services ?? [], mine: m.mine ?? [] } : null;
    kept.set('members', network);
    upgrade(m);
  }
  const want = new Map((network?.services ?? []).filter(s => s.id !== network.id).map(s => [s.id, s])), out = [];
  for (const [id, l] of links) if (!want.has(id)) { links.delete(id); l.end(); out.push(l); }
  for (const [id, s] of want) {
    const had = links.get(id), its = { id, name: s.name, url: s.url ?? '', key: s.key, system: s.system ?? '' };
    const l = had ?? new Link(home.on, its), moved = !!had && (had.url !== its.url || had.key !== its.key);
    Object.assign(l, its);
    if (!l.told || !l.mark) l.mark = drawn(s.mark) ?? l.mark;
    links.set(id, l);
    if (moved) l.pass = l.why = '';
    // One without an address is reached by nobody but those that it goes to itself.
    if (!l.url) l.why = 'nowhere'; else if (old) continue; else if (moved && l.ws) l.cut(); else if (!l.ws) { l.tries = 0; l.connect(); }
  }
  picturesFrom(several() || key ? picture : null);
  return out;
}
// A device that was paired before there were keys shows its own now, and is a member from then on.
let upgraded = false;
async function upgrade(m) {
  const mine = await myKey();
  if (!mine || upgraded || (m.devices ?? []).some(d => d.key === mine.line)) return;
  upgraded = true;
  fetch('/api/pair', { method: 'POST', ...home.auth, body: JSON.stringify({ key: mine.line }), cache: 'no-store' }).catch(() => { /* the next time */ });
}
// A picture that a terminal shows (§21.10): from the service that is looked at, or whichever has it.
async function picture(name) {
  const first = cur();
  let a = null;
  for (const l of [first, ...all().filter(l => l !== first && l.online)]) {
    try { a = await fetch(`${l.base}/api/picture/${name}`, l.auth); if (a.ok) return a; } catch { /* the next one */ }
  }
  return a ?? Response.error();
}

// All the tabs: each from the service that keeps it. One that two of them say they keep is with
// the one that took it over last, as they settle it among themselves. Those of a service that is
// away stay, grey: as it last told of them here, or as another one knows them.
function merge() {
  const best = new Map(), known = net()?.known ?? {};
  for (const l of all()) {
    const gone = several() && isAway(l), rank = l.online ? 2 : gone ? 0 : 1;
    for (const t of l.told ? l.tabs : known[l.id]?.tabs ?? []) {
      const had = best.get(t.id), c = { rank, from: l.id, tab: { ...t, of: l.home ? '' : l.id, ...(gone && { away: true }) } };
      if (!had || (rank - had.rank || (t.times ?? 0) - (had.tab.times ?? 0) || (c.from > had.from ? 1 : -1)) > 0) best.set(t.id, c);
    }
  }
  for (const [id, c] of closing) if (!best.delete(id) && c.ended) { clearTimeout(c.timer); closing.delete(id); }
  state.tabs = [...best.values()].map(c => c.tab);
  repoint();
}
// What shows a tab goes on with the service that keeps it now.
function repoint() {
  for (const p of panes()) {
    const to = p.id && linkOf(p.id);
    if (!to || to === p.at || (p.at === null && to === p.left)) continue;
    if (p.at?.online && p.stream !== null) p.at.say({ t: 'close', stream: p.stream });
    p.again();
  }
}
// The window of a computer is as it was left, with the tabs that are still there: known once
// every service has said which it keeps, or is away; not later than a few seconds after the first.
let isNew = true, first = 0;
const coming = () => isNew && (!first || performance.now() - first < 3000) && all().some(l => !l.told && !isAway(l) && (l.home || !!l.url));
function settle() {
  desk?.sync();
  if (!isNew || !first || coming()) return;
  isNew = false;
  begin();
}
// On a computer there is a terminal to type in, as in any other: not a page that says how to get one.
function begin() {
  if (!desk || desk.areas.some(a => a.tabs.length)) return;
  pane.none.textContent = '';
  say({ t: 'new', ...room() });
}

// A tab is gone from a service. Where there are several it may have gone to another one, which
// says so a moment later: what shows the tab then goes on there.
const moving = new Set();
function gone(l, stream) {
  const p = of(stream, l), id = p?.id;
  if (!p) return;
  const ends = () => { if (desk) desk.gone(stream); else if (stream === pane.stream) leave(W.gone); };
  if (!several()) return ends();
  p.at = null; p.left = l;
  repoint();
  setTimeout(() => { if (p.stream === stream) ends(); }, moving.has(id) ? 10000 : 1500);
}
// A service is no member any more: what showed its tabs shows nothing.
function left(o) {
  for (const p of panes()) if (p.at === o) { const s = p.stream; p.at = null; if (desk) desk.gone(s); else if (p === pane) leave(W.gone); }
}

// A tab goes to another service: that one opens it under its id, and the one that had it lets
// go when it hears of that. Its program goes on if it is held by the machine itself (tmux, or
// the small program there); else there is a new login, and the user is asked first.
const taken = new Map();
// sure: the user has said so already, in a table of several. What it gives back: why not, if so.
async function take(t, to, sure) {
  const from = serviceOf(t) ?? home, k = (net()?.known?.[from.id]?.tabs ?? []).find(x => x.id === t.id) ?? {};
  if (!to?.online || taken.get(t.id)?.asks) return W.cannotTake(called(to ?? home));
  if (!sure && (t.hangs ?? k.hangs) === 'ssh' && await ask({ title: W.reopenTitle(t.title, called(to)), text: W.reopenText, ok: W.reopen }) === null) return null;
  taken.set(t.id, { asks: true }); moving.add(t.id);
  show();
  const its = { title: t.title, host: t.host ?? k.host, hangs: t.hangs ?? k.hangs, times: Math.max(t.times ?? 0, k.times ?? 0), entry: k.entry, named: !!t.named };
  const r = await to.question({ t: 'take', tab: t.id, from: from.id, its, ...room(), light: day.matches, theme: themeFor(t.host).id, text: W.relogin(called(from), called(to)) }, 40000, true);
  setTimeout(() => moving.delete(t.id), 10000);
  if (r.why) {
    const why = r.why === 'none' ? W.why.none() : r.why === 'away' ? W.cannot(called(to)) : W.cannotTake(called(to));
    taken.delete(t.id);
    if (!sure) toast(why, 3500);
    show();
    return why;
  }
  // For a while the list says who has it now.
  taken.set(t.id, { by: to });
  setTimeout(() => { if (taken.get(t.id)?.by === to) taken.delete(t.id); show(); }, 30000);
  show();
  return null;
}
// Those that could have it instead.
const takers = t => (['tmux', 'kept', 'ssh'].includes(t.hangs) && !t.readOnly ? all().filter(l => l.online && l !== serviceOf(t)) : []);

// This page is not let in where it is from.
function refused(s) { return s.moved ? hasMoved(s.moved) : askToPair(); }

// Each service by itself: whether it is there, and how far away; from here another one is added (§23.14).
const aService = (l, tag) => {
  const off = isAway(l), r = el(tag, 'service' + (off ? ' off' : '')), mark = el('span', 'sign');
  mark.append(sign({ ...markOf(l), hollow: off }));
  r.append(mark, el('span', '', called(l)));
  return r;
};
$('machine').onclick = () => {
  if (!home.mac) return;
  showMenu(false);
  const rows = all().map(l => {
    const r = aService(l, several() ? 'button' : 'div');
    r.append(el('em', '', l.online ? (l.latency != null ? W.ms(l.latency) : '') : isAway(l) ? W.offline : W.reconnecting));
    if (several()) r.onclick = () => card(l);
    return r;
  });
  const add = el('button', 'service add'), plus = el('span', 'sign');
  plus.append(svg('0 0 12 12', '', ['path', { d: 'M6 1v10M1 6h10' }]));
  add.append(plus, el('span', '', W.addService));
  add.onclick = () => { showMenu(false); addService(); };
  dropMenu([...rows, el('hr'), add], $('machine'), undefined, true);
};
// When a service was last there, in words; '': not known.
function lastThere(l) {
  const n = net(), k = n?.known?.[l.id], at = l.told || !k?.ago ? l.since : (n.at ?? Date.now()) - k.ago * 1000, d = new Date(at);
  return !at ? '' : d.toDateString() === new Date().toDateString() ? d.toLocaleTimeString(W.locale, { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }) : when(Math.round(at / 1000), W);
}
// What can be done with one: what it keeps goes to one that is there; the one that this page is
// from is taken out on another one's page.
const withService = l => [...(l.online && all().some(x => x.online && x !== l) ? [[W.moveTabs, () => moveOut(l, false)]] : []), ...(l.home ? [] : [[W.remove, () => moveOut(l, true)]])];
// Where it leads, where its name does not say that already.
const whereIs = h => (h.detail === h.name ? '' : h.detail ?? '');
// How it is, in a line.
function howIs(l) {
  const off = isAway(l), since = off ? lastThere(l) : '';
  return { off, says: off ? (since ? W.offSince(since) : W.offline) : !l.online ? W.reconnecting : [W.sheet.online, l.latency != null ? W.ms(l.latency) : null, W.sheet.tabsOf(state.tabs.filter(t => serviceOf(t) === l).length)].filter(Boolean).join(' · ') };
}
// One of them: what it keeps, and where that can go.
function card(l) {
  const off = isAway(l), c = el('div', 'card'), top = aService(l, 'div'), acts = el('div', 'acts'), since = off ? lastThere(l) : '';
  const act = (text, does) => { const b = el('button', '', text); b.onclick = () => { showMenu(false); does(); }; return b; };
  top.append(el('i', '', W.hub));
  const says = off ? (since ? W.offSince(since) : W.offline) : [l.online && l.latency != null ? W.ms(l.latency) : null, W.keeps(state.tabs.filter(t => serviceOf(t) === l).length)].filter(Boolean).join(' · ');
  acts.append(...withService(l).map(([text, does]) => act(text, does)));
  c.append(top, el('p', '', says), acts);
  dropMenu([c], $('machine'), undefined, true);
}

// What this screen has room for, with the keyboard down and nothing written: a tab opened on a
// device is as large as that (§22.5).
const bare = {};
let full = {};
function room(p = pane) {
  const s = p.screen, cells = (cols, rows) => ({ cols: Math.min(500, Math.max(20, cols)), rows: Math.min(300, Math.max(5, rows)) });
  if (computer) {
    const r = cells(s.columnsAt(state.size), Math.floor((s.scroll.clientHeight - 4) / Screen.row(state.size)));
    s.measure(s.fontSize);
    return r;
  }
  const app = $('app'), was = app.className, width = innerWidth, up = app.classList.contains('up');
  app.classList.add('showing'); app.classList.remove('only', 'over');
  const under = $('under').offsetHeight - $('offer').offsetHeight;
  if (!up) full = { width, height: app.clientHeight };
  if (!up && $('strip').hidden && !$('text').value && ($('compose').hidden || wide.matches)) bare[width] = under;
  const high = (up && full.width !== width ? document.documentElement.clientHeight : full.height) - $('bar').offsetHeight - (bare[width] ?? under);
  const r = cells(s.columnsAt(state.size), Math.floor((high - 4) / Screen.row(state.size)));
  app.className = was;
  s.measure(s.fontSize);
  return r;
}

// MARK: A tab

function choose(id) {
  showMenu(false);
  if (desk) { tuck(); desk.choose(id); return keyboard.take(); }
  passed(id);
  state.over = false;
  while (stack.length) stack.pop().end();
  if (pane.id === id) return show();
  if (!wide.matches && !$('app').classList.contains('showing')) history.pushState({ tab: id }, '');
  $('app').classList.add('showing');
  if (!state.tabs.find(t => t.id === id)?.once) state.last = id;
  pane.look(id);
  show();
  keyboard.take();
}

function leave(why) {
  passed(null);
  pane.leave(why ?? W.pick);
  showMenu(false);
  $('app').classList.remove('showing');
  if (wide.matches) return show();
  if (history.state?.tab) history.back();
  show();
}

addEventListener('popstate', () => {
  if (desk) return;
  if (!wide.matches && stack.length > (history.state?.files ?? 0)) { while (stack.length > (history.state?.files ?? 0)) stack.pop().end(); show(); }
  if (pane.id && !wide.matches && !history.state?.tab) leave();
});
const goBack = () => (stack.length ? leaveFile(stack.at(-1)) : history.state?.tab ? history.back() : leave());
$('back').onclick = goBack;

// Without a tab there is nothing but the list.
function showList(on) {
  if (desk) {
    if (on != null) { state.over = on; if (!on) greets = false; if (state.side !== 'tabs') kept.set('docked', on); }
    $('app').classList.toggle('listed', state.over); $('app').classList.toggle('docks', page.docked());
    files.look();
    return desk.draw();
  }
  if (on != null && upright.matches) state.over = on;
  else if (on != null) { state.beside = on; kept.set('list', on); }
  const away = (!!pane.id || !!stack.length) && !(upright.matches ? state.over : state.beside);
  $('app').classList.toggle('away', away);
  $('side').ariaExpanded = !away;
  files.look();
  $('side').classList.toggle('waits', state.tabs.some(t => t.state === 'blocked' && !t.away && t.id !== pane.id));
}
$('side').onclick = () => showList($('app').classList.contains('away'));
$('shade').onclick = () => showList(false);
upright.addEventListener('change', () => { state.over = false; showList(); });
// At once in the new width, not after the wait below.
$('list').addEventListener('transitionend', e => { if (e.target === $('list') && pane.id && pane.grid) pane.place(); });
const tuck = () => { if (greets || !page.docked()) showList(false); };

// From the left edge to the right: back, on a tablet the list. iOS does so itself in Safari, and then ends the touch;
// not in a page opened from the home screen.
let edge = null;
$('view').addEventListener('touchstart', e => { const t = e.touches[0]; edge = e.touches.length === 1 && t.clientX < 24 && (!wide.matches || $('app').classList.contains('away')) ? t : null; }, { passive: true });
$('view').addEventListener('touchcancel', () => { edge = null; });
$('view').addEventListener('touchend', e => { const t = e.changedTouches[0], from = edge; edge = null; if (from && t.clientX - from.clientX > 70 && Math.abs(t.clientY - from.clientY) < 60) wide.matches ? showList(true) : goBack(); });

// Closed or loaded again: this page does not come back.
addEventListener('pagehide', e => { endClosed(); for (const d of opened()) d.flush(); if (!e.persisted) for (const l of all()) { l.say({ t: 'bye' }); l.peer = ''; } });
document.addEventListener('visibilitychange', () => {
  const part = () => { endClosed(); for (const l of all()) l.part(); };
  clearTimeout(away);
  // iOS cuts the line soon after anyway. A window that is covered goes on for a while; for the
  // whole night it would keep the Mac awake.
  if (document.hidden) for (const d of opened()) d.flush();
  if (document.hidden) { if (computer || ports.waits) away = setTimeout(part, computer ? 300000 : 30000); else part(); return; }
  show();
  for (const l of all()) { l.tries = 0; l.connect(); }
  // Out of date, as far as anybody knows.
  setTimeout(() => { for (const p of panes()) if (p.at && !p.at.online) p.stage.classList.toggle('old', !!p.id); }, 400);
});
addEventListener('online', () => { for (const l of all()) { l.tries = 0; l.connect(); } });

// MARK: What is shown

// The colours are each device's own (§23.14): the theme chosen here, or else ours by the night and
// the day of this device; and for the tabs of a machine the one chosen for it here. All of them
// are the service's to say (`themes.js`); which one, only this device knows.
const day = matchMedia('(prefers-color-scheme: light)'), themeOf = id => palettes.themes.find(t => t.id === id);
const themed = id => themeOf(id) ?? themeOf(palettes.automatic[day.matches ? 'light' : 'dark']);
// Of the page; of a machine by its name, null: as the page.
const picked = () => kept.get('theme', null), own = name => (name && kept.get('themeOf', {})[name]) || null;
const themeFor = name => themed(own(name) ?? picked());
function paintAll() {
  const c = themed(picked()).colors, its = t => ({ dark: t.colors.dark, bar: bar(t.colors), ui: { ...t.colors.ui, bg: t.colors.terminal.background } }), a = palettes.automatic;
  paintPage(c);
  // For the next time (early.js): by night and by day, where it goes by them.
  kept.set('looks', themeOf(picked()) ? its(themeOf(picked())) : { ...its(themeOf(a.dark)), light: its(themeOf(a.light)) });
  for (const p of panes()) if (p.id) p.screen.setColors(page.colors(p.tab));
}
// What a service says in ours, in the colours of this device: the colour of a sign.
function tint(k) {
  const t = themed(picked()), ours = themeOf(palettes.automatic.dark), i = ours.marks.indexOf(k.color), tag = Object.keys(ours.tags).find(n => ours.tags[n] === k.color);
  return i >= 0 ? t.marks[i] : tag ? t.tags[tag] : (!t.colors.dark && k.light) || k.color;
}
// Chosen here. id: null, as the page or as the device; name: for a machine.
function paintBy(id, name) {
  if (name == null) kept.set('theme', id === palettes.automatic.id ? null : id);
  else { const all = kept.get('themeOf', {}); if (id) all[name] = id; else delete all[name]; kept.set('themeOf', all); }
  paintAll(); shown = ''; show();
}
day.addEventListener('change', () => { paintAll(); shown = ''; show(); });
const bar = c => (computer ? c.ui.chrome : c.ui.panel);
function paintPage(c) {
  const s = document.documentElement.style, ui = c.ui;
  for (const k in ui) s.setProperty('--' + k, ui[k]);
  // Each terminal of a computer has its own; what is beside them goes with the page.
  if (computer) s.setProperty('--bg', c.terminal.background);
  const meta = document.querySelector('meta[name=theme-color]'), was = meta.content;
  meta.content = bar(c);
  s.colorScheme = c.dark ? 'dark' : 'light';
  if (was.toLowerCase() !== meta.content.toLowerCase()) barsAgain();
}
// Safari on a phone or tablet colours its own bars by the first picture of a page, and looks
// again only after the page was not drawn for a moment. Not under a sheet, where that does
// nothing, and not under a keyboard on the screen, which would go away with what it types into.
let barsDue = false;
async function barsAgain() {
  if (!('standalone' in navigator) || barsDue) return;
  barsDue = true;
  const view = window.visualViewport, up = () => view && document.documentElement.clientHeight - view.height > 100 && view.scale < 1.01, frame = () => new Promise(r => requestAnimationFrame(r));
  for (;;) {
    const sheet = document.querySelector('dialog[open]');
    if (sheet) await new Promise(r => sheet.addEventListener('close', r, { once: true }));
    else if (up()) await new Promise(r => view.addEventListener('resize', r, { once: true }));
    else break;
  }
  const had = document.activeElement, s = document.body.style;
  s.visibility = 'hidden';
  await frame(); await frame();
  s.visibility = '';
  barsDue = false;
  if (had && had !== document.body && document.activeElement !== had) had.focus({ preventScroll: true });
}

// The machines: the services, each with terminals of its own, and those that the one this page is from logs in to.
// One that runs a service of the network is that service's row, not a machine beside it (§23.14).
function machines() {
  const runs = new Map(home.hosts.filter(h => links.has(h.serviceId)).map(h => [h.serviceId, h.name]));
  return !home.mac ? [] : [...(several() ? all().map(s => ({ ...markOf(s), name: called(s), hub: true, of: s.home ? '' : s.id, ...(runs.has(s.id) && { host: runs.get(s.id) }) })) : [home.mark && { ...home.mark, name: home.mac, hub: true }]), ...home.hosts.filter(h => !links.has(h.serviceId))].filter(Boolean);
}
// The same, to see the files of (§23.15): { name, on, go }, without `go` one that is away. A machine
// that several services log in to is asked through the one that is looked at, else the one that
// keeps its tabs, else the one that this page is from.
function places() {
  const now = side(), here = files.host, has = (l, name) => !!l?.online && l.hosts.some(h => h.name === name);
  const way = (name, keeper) => [cur(), links.get(keeper), home].find(l => has(l, name));
  const seen = new Set(), out = machines().map(h => {
    const s = h.hub ? (h.of ? links.get(h.of) : home) : null, name = s ? h.host : h.name, l = s?.online ? s : way(name, h.keeper);
    // Known to the service that is looked at by this name, or as the one that runs there.
    const its = now.hosts.find(x => x.name === here), on = s ? (now === s && here === null) || (!!s.id && its?.serviceId === s.id) : here === name;
    seen.add(h.name).add(name);
    return { name: h.name, on, go: l && (() => visit(l, s?.online ? null : name)) };
  });
  // What only that one knows: it is of an older version, and its list is its own.
  for (const h of now.hosts) if (!seen.has(h.name) && !links.has(h.serviceId) && h.serviceId !== home.id) out.push({ name: h.name, on: here === h.name, go: () => visit(now, h.name) });
  return out;
}
function visit(l, host, path) {
  if (l !== side()) aside = l === cur() ? null : { link: l, tab: state.last };
  const r = files.go(host, path);
  show();
  return r;
}

function show() {
  // On a computer a tab keeps its place in the list, and says there that it waits.
  const tabs = sorted(), there = tabs.filter(t => !t.away), waiting = there.filter(t => !desk && t.state === 'blocked'), others = there.filter(t => !waiting.includes(t)), here = others.filter(t => t.loose && !serviceOf(t)?.server), macs = others.filter(t => !here.includes(t));
  showMachine(); showLatency();
  $('scripts').hidden = !home.mac || !agents.commands().length;
  const parts = [];
  const group = (title, l, kind = '') => { const g = el('div', (l.length > 1 ? 'group' : 'group one') + kind); g.append(title, ...l.map((t, i) => row(t, i === l.length - 1))); parts.push(g); };
  const named = (title, l) => { if (l.length) group(el('h3', '', title), l); };
  named(W.waiting, waiting);
  named(W.here, here);
  named(here.length ? W.macs : waiting.length ? W.others : W.all, macs);
  if (!state.tabs.length && home.mac) parts.push(el('h3', '', several() ? W.noTabsAll : W.noTabs(home.mac)));
  // What programs run through carTerm just now (§24.7).
  const works = agents.list(() => ring(null));
  if (works) { const g = el('div', 'group one'); g.append(works[0], ...works[1]); parts.push(g); }
  // Those of a service that is away, under its name: until it is back, or another one has them.
  const off = several() ? all().filter(isAway) : [];
  for (const l of off) {
    // In a narrow list it breaks between its parts, not inside one; the dot between two of them is
    // drawn (app.css), so that a line does not begin with one.
    const h = el('h3', 'off'), mark = el('span', 'sign'), says = el('span', 'says'), parts = el('span', 'parts');
    mark.append(sign({ ...markOf(l), hollow: true }));
    parts.append(...awayWords(l).split(' · ').map(s => el('span', '', s)));
    says.append(parts); h.append(mark, says);
    group(h, tabs.filter(t => t.away && serviceOf(t) === l), ' away');
  }
  const l = machines();
  // The services and the machines, each under their name; where there is one service, it is a
  // machine like the others (§23.15).
  if (home.mac) parts.push(...(several() ? [el('h3', '', W.hubs), ...l.filter(h => h.hub).map(host)] : []), el('h3', '', W.hosts), ...l.filter(h => !several() || !h.hub).map(host), adding());
  const sign2 = JSON.stringify([tabs, l, all().map(s => [s.online, isAway(s), s.why, s.since]), [...taken].map(([id, t]) => [id, !!t.asks]), pane.id, state.held, W === words.zh, agents.sign()]);
  // Not under a finger: the row that is held or pulled would be gone.
  if (sign2 !== shown && !press) { shown = sign2; const y = $('tabs').scrollTop; $('tabs').replaceChildren(...parts); $('tabs').scrollTop = y; setup.changed(); }
  const t = tab(), f = front(), c = side();
  if (t) { $('title').textContent = t.title; if (!t.once) state.last = t.id; }
  $('app').classList.toggle('filed', !!stack.length);
  // What is open to other devices is said by each service of itself.
  if (c !== looked) { looked = c; ports.clear(); if (c.doors) ports.told(c.doors); }
  showList();
  typing.look(t, !!t && !!serviceOf(t)?.online);
  offer(t);
  // Nothing is to be had of a tab while its service is away.
  for (const p of panes()) if (p.id && !p.grid) { const s = linkOf(p.id); if (s && isAway(s)) p.none.textContent = W.awayOne(called(s)); }
  if (desk) { document.title = (f ?? t)?.title ?? 'carTerm'; return; }
  $('bar').style.visibility = pane.id ? '' : 'hidden';
  if (!pane.id && !pane.none.textContent) pane.none.textContent = W.pick;
}
let shown = '', looked = null;
// Since when a service is away, as far as anybody knows: when its line here was cut, or when the others last heard it.
function awayWords(l) {
  if (l.why && l.why !== 'away') return W.cannot(called(l));
  const at = lastThere(l);
  return at ? W.awaySince(called(l), at) : W.awayOne(called(l));
}

// Which service this is, or which there are; and what there is to say when none of them answers.
function showMachine() {
  const { mac } = home, many = several(), off = all().filter(isAway), lost = (many ? off.length > links.size : home.lost) && !(desk && state.tabs.length);
  const marks = many ? all().map(l => sign({ ...markOf(l), hollow: off.includes(l) })) : home.mark ? [sign(home.mark)] : [];
  if (!many && marks[0] && lost) Object.assign(marks[0].style, { fill: 'none', stroke: 'var(--warn)', strokeWidth: 1.3 });
  $('machine').disabled = !mac;
  $('mark').replaceChildren(...marks);
  $('mac').textContent = many ? W.services(links.size + 1) : mac || 'carTerm';
  $('machine').classList.toggle('many', many);
  $('gear').hidden = !mac;
  $('hub').textContent = W.hub; $('hub').hidden = many || home.lost || !mac;
  $('app').classList.toggle('lost', lost); $('lost').hidden = !lost;
  if (!lost) return;
  const seen = kept.get('seen', 0), [h, text, again, last, hint, instead] = $('lost').children;
  h.textContent = many ? W.cannotAny : W.cannot(mac || 'carTerm'); text.textContent = many ? '' : W.hubOff; again.textContent = W.retry;
  last.textContent = seen ? W.last(when(seen, W)) : ''; hint.textContent = W.tailscale;
  instead.hidden = true;
}
$('lost').children[2].onclick = e => {
  const b = e.currentTarget;
  b.disabled = true; setTimeout(() => { b.disabled = false; }, 1200);
  for (const l of all()) { l.tries = 4; clearTimeout(l.retry); if (!l.home) l.connect(); }
  home.told ? home.connect() : start();
};

function showLatency() {
  if (several()) for (const r of $('tabs').querySelectorAll('[data-of], [data-own]')) { const s = r.dataset.of ? links.get(r.dataset.of) : home; if (s && !isAway(s)) r.querySelector('.side').textContent = s.latency != null ? W.ms(s.latency) : ''; }
  const c = cur(), many = several(), off = many ? all().filter(isAway).length : 0, now = c.latency != null ? ' · ' + W.ms(c.latency) : '';
  $('count').replaceChildren(many ? (off ? warning(W.awayFew(off)) : '') : c.lost ? warning(W.lost) : c.online || !c.mac ? el('span', 'ms', now.slice(3)) : warning(W.reconnecting));
  if (desk) {
    const said = front()?.status;
    return desk.status.replaceChildren(!c.online ? warning(many && isAway(c) ? W.awayOne(called(c)) : c.lost ? W.lost : W.reconnecting) : said ? el('span', 'now', said + (said === W.unsaved ? ` · ${apple ? '⌘' : 'Ctrl+'}S` : '')) : many ? called(c) + now : now.slice(3));
  }
  const t = tab();
  if (!t) return;
  $('place').replaceChildren(...(c.online ? [t.broken ? warning(t.broken) : t.place, (t.readOnly ? ' · ' + W.readOnly : '') + now] : [warning(t.away ? W.awayOne(called(c)) : W.reconnecting)]));
}
const warning = s => el('b', '', s);

const shapes = {
  circle: ['circle', { cx: 6, cy: 6, r: 4.8 }], square: ['rect', { x: 1.6, y: 1.6, width: 8.8, height: 8.8, rx: 1.2 }],
  diamond: ['path', { d: 'M6 .6 11.4 6 6 11.4 .6 6z' }], triangle: ['path', { d: 'M6 1 11.4 10.6H.6z' }],
};
function sign(t) {
  if (t.file) return shapesOf.file();
  // A tab, where there are several services: by the one that keeps it (§23.14), hollow while that is away.
  const k = t.id && several() ? { ...markOf(serviceOf(t) ?? home), hollow: !!t.away } : t;
  if (!k.shape) { const s = svg('0 0 15 12', '', ['rect', { x: 2.4, y: 1, width: 10.2, height: 7.4, rx: 1.2 }], ['path', { d: 'M.6 10.6h13.8' }]); s.style.width = '15px'; s.style.strokeWidth = 1.2; if (k.hollow) s.style.opacity = .5; return s; }
  const s = svg('0 0 12 12', '', shapes[k.shape] ?? shapes.circle), c = tint(k);
  s.style.width = '12px';
  Object.assign(s.style, k.hollow ? { fill: 'none', stroke: c, strokeWidth: 1.3 } : { fill: c, stroke: 'none' });
  return s;
}

// How it is doing.
function signs(t) {
  if (t.file) return t.dirty ? [el('span', 'dot dirty')] : [];
  const out = [], color = { blocked: '--warn', error: '--bad', done: '--good', attention: '--mark' }[t.state];
  if (t.progress >= 0) out.push(ring(t.progress)); else if (t.progress === -1 || t.state === 'working') out.push(ring(null));
  if (color) { const d = el('span', 'dot'); d.style.background = `var(${color})`; out.push(d); }
  return out;
}

function row(t, last) {
  const b = el('div', 'tab' + (last ? ' last' : '') + (t.id === pane.id ? ' current' : '') + (t.id === state.held ? ' held' : '')), go = el(t.away ? 'div' : 'button', 'go'), grip = el('span', 'grip');
  grip.append(svg('0 0 16 12', '', ['path', { d: 'M1 1.5h14M1 6h14M1 10.5h14' }]));
  const mark = el('span', 'sign'); mark.append(sign(t));
  const what = el('div', 'what'), sub = el('div', 'sub'), side = el('div', 'side'), by = taken.get(t.id)?.by, inside = el('div', 'in');
  if (t.away) sub.textContent = t.place ?? t.host ?? '';
  else if (by && by === serviceOf(t)) sub.textContent = W.takenBy(called(by));
  else if (t.state === 'blocked') sub.append(warning(t.words + (t.detail ? W.colon : '')), t.detail ?? '');
  else sub.textContent = t.broken ? `${t.place} · ${t.broken}` : t.words && t.state !== 'working' ? `${t.place} · ${t.words}` : t.place;
  what.append(el('div', 'name', t.title), sub);
  inside.append(what, side);
  go.append(mark, inside);
  b.append(grip, go);
  if (t.away) {
    // It is with a service that is away: another one can have it, if its machine is another one still.
    const to = main(), act = el('button', 'act', t.hangs === 'ssh' ? W.reopen : W.take);
    act.disabled = !!taken.get(t.id)?.asks; act.onclick = () => take(t, to);
    if (to.online && takers(t).includes(to)) inside.append(act);
    return b;
  }
  b.dataset.id = t.id;
  if (desk && t.state === 'blocked') side.append(t.words ?? '');
  if (t.progress >= 0) side.append(t.progress + '%');
  if (t.readOnly) side.append(W.readOnly);
  side.append(...signs(t));
  if (desk) b.title = [t.title, t.place, t.broken ?? t.words].filter(Boolean).join('\n');
  b.onclick = e => { if (!grip.contains(e.target)) choose(t.id); };
  return b;
}

// MARK: The list under a finger (§21.9)

// As this device has put them; those it does not know yet come last, in the Mac's order.
function sorted() {
  const at = new Map(state.order.map((id, i) => [id, i]));
  return state.tabs.slice().sort((a, b) => (at.get(a.id) ?? 1e6) - (at.get(b.id) ?? 1e6));
}

// press: a finger is on the list. dull: the tap that is ending is not one on a tab.
let press = null, dull = false;
// It has a menu: a tab, a machine, a service.
const asks = r => !!r && !!(r.dataset.id || r.dataset.host || r.dataset.of);
const list = $('tabs');
list.addEventListener('pointerdown', e => {
  const r = e.target.closest('.tab');
  dull = false;
  if (!e.isPrimary || e.button || press?.pulls) return;
  clearTimeout(press?.wait);
  press = { x: e.clientX, y: e.clientY };
  if (!asks(r)) return;
  if (e.target.closest('.grip')) return pull(e, r);
  if (e.pointerType !== 'mouse') press.wait = setTimeout(() => { dull = true; options(r); }, 450);
});
list.addEventListener('pointermove', e => { if (press?.wait && Math.hypot(e.clientX - press.x, e.clientY - press.y) > 9) clearTimeout(press.wait); });
// The tap itself comes only now.
const lift = () => { const p = press; if (!p || p.pulls) return; clearTimeout(p.wait); setTimeout(() => { if (press === p) { press = null; show(); } }, 60); };
addEventListener('pointerup', lift); addEventListener('pointercancel', lift);
list.addEventListener('click', e => { if (dull) { dull = false; e.stopPropagation(); e.preventDefault(); } }, true);
list.addEventListener('contextmenu', e => {
  const r = e.target.closest('.tab');
  if (!asks(r)) return;
  e.preventDefault();
  if (state.held) return;
  clearTimeout(press?.wait);
  options(r);
});

// A tab by its three lines, up and down among those of its group.
function pull(e, r) {
  const all = [...r.parentNode.querySelectorAll('.tab')], from = all.indexOf(r), high = r.offsetHeight, start = list.scrollTop, grip = e.target.closest('.grip'), edge = 56;
  let y = e.clientY, to = from, frame = 0;
  press.pulls = true;
  e.preventDefault();
  grip.setPointerCapture(e.pointerId);
  r.classList.add('pulled'); list.classList.add('pulling');
  const set = () => {
    const by = Math.max(-from * high - 14, Math.min((all.length - 1 - from) * high + 14, y - e.clientY + list.scrollTop - start));
    to = Math.max(0, Math.min(all.length - 1, from + Math.round(by / high)));
    r.style.transform = `translateY(${by}px)`;
    all.forEach((o, i) => { if (o !== r) o.style.transform = i > from && i <= to ? `translateY(${-high}px)` : i < from && i >= to ? `translateY(${high}px)` : ''; });
  };
  // At the edge of the list the rest of it comes along.
  const go = () => {
    const box = list.getBoundingClientRect(), up = box.top + edge - y, down = y - box.bottom + edge, was = list.scrollTop;
    if (up > 0 || down > 0) list.scrollTop += up > 0 ? -Math.min(12, up / 4) : Math.min(12, down / 4);
    if (list.scrollTop !== was) set();
    frame = requestAnimationFrame(go);
  };
  const move = m => { y = m.clientY; set(); };
  const end = u => {
    cancelAnimationFrame(frame);
    grip.removeEventListener('pointermove', move); grip.removeEventListener('pointerup', end); grip.removeEventListener('pointercancel', end);
    if (u.type === 'pointercancel') { to = from; all.forEach(o => { o.style.transform = ''; }); }
    r.classList.replace('pulled', 'put');
    r.style.transform = to === from ? '' : `translateY(${(to - from) * high}px)`;
    setTimeout(() => {
      if (to !== from) {
        const ids = all.map(o => o.dataset.id), order = sorted().map(t => t.id), places = ids.map(id => order.indexOf(id)).filter(i => i >= 0).sort((a, b) => a - b);
        ids.splice(to, 0, ...ids.splice(from, 1));
        ids.filter(id => order.includes(id)).forEach((id, i) => { order[places[i]] = id; });
        state.order = order; kept.set('order', order);
      }
      press = null; shown = ''; list.classList.remove('pulling');
      show();
    }, 160);
  };
  grip.addEventListener('pointermove', move); grip.addEventListener('pointerup', end); grip.addEventListener('pointercancel', end);
  frame = requestAnimationFrame(go);
}
function adding() {
  const b = el('button', 'tab host last adding'), mark = el('span', 'sign'), inside = el('div', 'in');
  mark.append(svg('0 0 12 12', '', ['path', { d: 'M6 1v10M1 6h10' }]));
  inside.append(el('div', 'name', W.sheet.addEither));
  b.append(mark, inside);
  b.onclick = () => { showMenu(false); dropMenu([item(W.sheet.addMachine + '…', () => setup.machine('')), item(W.addService, addService)], b, inside.getBoundingClientRect().left - 14, true); };
  return b;
}
// A tap opens a tab there: on a service, a terminal of its own.
function host(h) {
  // Away as its tabs are (`isAway`): one that has not answered yet in the first moment is not.
  const s = h.of ? links.get(h.of) : home, off = !!h.hub && several() && (!s || isAway(s));
  const b = el('button', 'tab host' + (off ? ' off' : '') + (h.name === state.held ? ' held' : '')), mark = el('span', 'sign'), inside = el('div', 'in');
  mark.append(sign(off ? { ...h, hollow: true } : h));
  const side = el('div', 'side' + (off ? ' bad' : ''), off ? W.offline : h.hub ? (several() ? s?.latency != null ? W.ms(s.latency) : '' : W.hub) : h.readOnly ? W.readOnly : whereIs(h)), by = h.hub ? null : links.get(h.keeper);
  // Another service keeps its tabs.
  if (by) { const k = el('span', 'by'); k.append(sign(markOf(by))); k.title = called(by); side.append(k); }
  inside.append(el('div', 'name', h.name), side);
  b.append(mark, inside);
  // A service that is away, on a machine that the one this page is from logs in to: from there.
  const from = off && h.host ? h.host : null;
  // What it is can still be looked at: held, or with the right button.
  b.ariaDisabled = (off && !from) || !!h.readOnly;
  // The settings of a machine are those that the service this page is from has of it.
  if (s === home) b.dataset.host = h.name; else if (h.host) b.dataset.host = h.host;
  if (h.of) b.dataset.of = h.of; else if (h.hub) b.dataset.own = '';
  if (desk && h.detail) b.title = h.detail;
  b.onclick = () => { if (from) connect(from); else if (off) options(b); else if (h.hub) say({ t: 'new', ...room() }, s); else if (!h.readOnly) connect(h.name); };
  return b;
}
// A tab on a machine is opened at the service that keeps its tabs (§23.14), while that one is
// there and knows the machine; else at the one this page is from.
function connect(name) {
  const k = links.get(home.hosts.find(h => h.name === name)?.keeper);
  say({ t: 'new', host: name, ...room() }, k?.online && k.hosts.some(x => x.name === name && !x.readOnly) ? k : home);
}
$('gear').onclick = () => setup.settings();
const runs = e => { showMenu(false); dropMenu([el('h3', '', W.agent.scripts), ...agents.items()], e, undefined, true); };
$('scripts').onclick = () => runs($('scripts'));
$('add').onclick = () => say({ t: 'new', ...room() });
$('again').onclick = () => say({ t: 'reconnect', tab: pane.id });
function ring(n) {
  return svg('0 0 15 15', 'ring' + (n == null ? ' busy' : ''), ['circle', { cx: 7.5, cy: 7.5, r: 5.6, class: 'track' }],
    ['circle', { cx: 7.5, cy: 7.5, r: 5.6, class: 'done', pathLength: 100, 'stroke-dasharray': `${Math.max(1, n ?? 28)} 100`, transform: 'rotate(-90 7.5 7.5)' }]);
}

// MARK: The menu

const item = (text, act, checked) => { const b = el('button', checked ? 'on' : ''); b.append(el('span', '', text)); b.onclick = () => { showMenu(false); act(); }; return b; };
// What can be done with a tab, wherever it is asked for.
function deeds(t) {
  const l = [item(W.rename, () => rename(t))];
  if (t.readOnly) return [l, []];
  l.push(item(W.copy, () => say({ t: 'new', like: t.id, ...room() })));
  if (t.over) l.push(item(W.again, () => say({ t: 'reconnect', tab: t.id })));
  if (t.tmux) l.push(item(W.keys.detach, () => say({ t: 'detach', tab: t.id })));
  // To another service of the network (§23.14).
  const to = takers(t);
  if (to.length) l.push(el('h3', '', W.handOver), ...to.map(s => item(called(s), () => take(t, s))));
  const shut = item(W.close, () => close(t));
  shut.classList.add('bad');
  return [l, [shut]];
}

// Of a machine and of a service, in three parts as on the Mac (§23.15): what opens something, what
// is its own, and last its settings and how it goes. h: its name, where the service that this page
// is from has it; l: its service.
function ofMachine(h, l, r) {
  const S = W.sheet, its = home.hosts.find(x => x.name === h), files = places().find(p => p.name === (l ? called(l) : h))?.go, deeds = l ? withService(l) : [], leaves = deeds.find(d => d[0] === W.remove);
  const first = r.ariaDisabled === 'true' ? [] : [item(l?.online || h === home.mac ? W.add : S.connect, () => r.click())];
  if (files) first.push(item(W.files, () => { setSide('files'); showList(true); files(); }));
  const own = deeds.filter(d => d !== leaves).map(([text, act]) => item(text, act));
  if (its && !l && several()) own.push(item(S.keeps, () => keepers(its)));
  // A red one on a Mac is changed there alone.
  const color = (its && (home.server || !its.readOnly)) || (h && h === home.mac);
  if (color) { const box = el('div', 'tint', S.tag), k = its ?? home.mark; box.append(setup.dots(tagOf(k), c => { showMenu(false); recolor(h, c, its?.readOnly); })); own.push(box); }
  const asked = its && !l && state.tabs.find(t => !t.over && !t.away && t.key === h);
  if (asked) own.push(item(S.keyLogin, () => byKey(asked)));
  const last = [item(S.settingsOf, () => { if (h) return setup.machine(h); setup.settings('services'); setup.service(l); })], bad = leaves ? item(...leaves) : its?.own && !l && color ? item(S.dropIt, () => setup.drop(h)) : null;
  if (bad) { bad.classList.add('bad'); last.push(bad); }
  return [first, own, last].filter(p => p.length).flatMap((p, i) => (i ? [el('hr'), ...p] : p));
}
// The colour that was chosen for it; null: that of its name.
function tagOf(k) { const ours = themeOf(palettes.automatic.dark); return ours.marks.includes(k.color) ? null : Object.keys(ours.tags).find(n => ours.tags[n] === k.color) ?? null; }
const setOf = async (name, set) => { const r = await home.question({ t: 'keep', name, was: name, set }, 20000); if (r.why) toast(setup.why(r.why), 3000); };
async function recolor(name, color, red) {
  const S = W.sheet;
  if (red && name !== home.mac && await ask({ title: S.noRed(name), text: S.noRedText, ok: S.noRedDo }) === null) return;
  setOf(name, { color });
}
// Who has the tabs that are opened on it: one that knows it. A Mac's own list has no word for
// the Mac itself: it is the one that opens them.
function keepers(h) {
  const S = W.sheet, r = list.querySelector(`[data-host="${CSS.escape(h.name)}"]`), has = l => l === home || l.hosts.some(x => x.name === h.name && !x.readOnly), now = all().find(l => l.id && l.id === h.keeper);
  const one = (text, id, on) => item(text, () => { if (!on) setOf(h.name, { keeper: id }); }, on);
  if (r) dropMenu([el('h3', '', S.keeper(h.name)), one(S.opener, null, !now), ...all().filter(l => l === now || l.online && l.id && (l !== home || home.server) && has(l)).map(l => one(called(l), l.id, l === now))], r, r.querySelector('.in').getBoundingClientRect().left - 14);
}
// The key of the service on the machine of that tab.
async function byKey(t) {
  const r = await linkOf(t.id)?.question({ t: 'set', what: 'login', value: t.id }) ?? { why: 'none' };
  toast(r.why ? setup.why(r.why) : W.sheet.nowKey(t.key), 3500);
  return !r.why;
}

// Of a tab in the list, by its row.
function options(r) {
  const h = r.dataset.host, l = links.get(r.dataset.of) ?? (h === home.mac ? home : null);
  shown = '';
  if (h || l) {
    showMenu(false);
    state.held = l ? called(l) : h; r.classList.add('held');
    return dropMenu(ofMachine(h, l, r), r, r.querySelector('.in').getBoundingClientRect().left - 14, true);
  }
  const t = state.tabs.find(t => t.id === r.dataset.id);
  if (!t) return;
  showMenu(false);
  state.held = t.id; r.classList.add('held');
  dropMenu(deeds(t).flat(), r, r.querySelector('.in').getBoundingClientRect().left - 14, true);
}
// Under what was tapped, or over it where there is no room.
function dropMenu(items, e, x = e.getBoundingClientRect().left, plain = !items.some(i => i.className === 'on')) {
  const m = $('menu'), box = e.getBoundingClientRect(), all = $('app').getBoundingClientRect();
  m.removeAttribute('style');
  m.replaceChildren(...items);
  m.classList.toggle('plain', plain);
  $('veil').hidden = m.hidden = false; begun = false;
  const h = m.offsetHeight, under = box.bottom - all.top + 4;
  m.style.right = 'auto'; m.style.left = Math.max(8, Math.min(x - all.left, all.width - m.offsetWidth - 8)) + 'px';
  // Below; above if it fits only there; else below, and it scrolls.
  const over = box.top - all.top - h - 4, fits = under + h < all.height - 8, up = !fits && (over >= 8 || under > all.height / 2);
  m.style.top = (up ? Math.max(8, over) : under) + 'px';
  if (!fits) m.style.maxHeight = (up ? box.top - all.top - 12 : all.height - under - 8) + 'px';
}
// Only a touch that begins there ends it: not the end of the one that opened the menu.
let begun = false;
$('veil').addEventListener('pointerdown', () => { begun = true; if (desk) setTimeout(() => showMenu(false)); });
$('veil').addEventListener('click', () => { if (begun) showMenu(false); });
$('veil').addEventListener('contextmenu', e => { e.preventDefault(); showMenu(false); });

function showMenu(on) {
  const m = $('menu'), t = tab();
  $('veil').hidden = m.hidden = !on || !t;
  begun = false;
  if (state.held) { state.held = null; show(); }
  if (m.hidden) return;
  m.removeAttribute('style'); m.classList.remove('plain');
  const [first, last] = deeds(t);
  const own = agents.items();
  m.replaceChildren(...first, ...looks(t, pane), ...(own.length ? [el('h3', '', W.agent.scripts), ...own] : []), item(W.sheet.settingsOf, () => setup.settings()), ...last);
}
// How its terminal looks; the size of the text is that of all of them.
function looks(t, p) {
  const out = [], folded = p.folds;
  const set = v => { if (p.single) { state.views.set(t.id, v); placed(); } else chosen.view(v); };
  if (!t.loose) out.push(el('h3', '', W.width), item(W.fold, () => set('fold'), folded), item(W.likeMac, () => set('mac'), !folded));
  if (folded || desk) out.push(sizes());
  if (desk) out.push(item(W.numbers, () => chosen.numbers(!state.numbers), state.numbers));
  return out;
}

// What holds for all of them, here and in the settings: each says what it is, and sets it.
const chosen = {
  size(n) {
    if (n == null) return state.size;
    state.size = Math.max(8, Math.min(28, n)); kept.set('size', state.size);
    placed(); for (const d of opened()) d.scale();
    clearTimeout(resizing); resizing = setTimeout(told, 350);
  },
  view(v) { if (v == null) return state.view; state.view = v; kept.set('view', v); placed(); },
  numbers(on) { if (on == null) return state.numbers; state.numbers = on; kept.set('numbers', on); placed(); told(); },
  hidden: on => (on == null ? files.hidden : files.shows(on)), remotes: on => (on == null ? git.remotes : git.draws(on)),
};
const placed = () => { for (const p of panes()) if (p.grid) p.place(); }, told = () => panes().forEach(p => p.id && p.tell());
function sizes() {
  const r = el('div', 'size'), step = d => { chosen.size(state.size + d); n.textContent = state.size; };
  const less = el('button', '', '−'), n = el('b', '', state.size), more = el('button', '', '+');
  less.onclick = () => step(-1); more.onclick = () => step(1);
  r.append(el('span', '', W.size), less, n, more);
  return r;
}

// Of a tab in the row above a terminal, on a computer: with the keys that do the same.
function tabMenu(t, x, y) {
  const here = (text, keys, act) => { const b = item(text, () => { desk.choose(t.id); act(); }); b.append(el('kbd', '', keys)); return b; };
  showMenu(false);
  if (t.file) return putMenu([...t.menu(), el('hr'), item(W.closeIt, () => desk.drop(t.id))], x, y);
  const [first, last] = deeds(t), line = () => el('hr'), of = desk.of(t.id).pane;
  const split = t.readOnly ? [] : [here(W.right, 'Ctrl+Shift+D', () => desk.split('right')), here(W.down, 'Ctrl+Shift+E', () => desk.split('down'))];
  putMenu([here(W.find + '…', 'Ctrl+Shift+F', () => desk.seek()), ...split, line(), ...first, line(), ...looks(t, of), line(), ...(t.loose ? [] : [item(W.takeOut, () => desk.drop(t.id))]), ...last], x, y);
}
function putMenu(items, x, y) {
  const m = $('menu');
  m.replaceChildren(...items);
  m.removeAttribute('style'); m.classList.remove('plain');
  $('veil').hidden = m.hidden = false;
  m.style.right = 'auto';
  m.style.left = Math.max(4, Math.min(x, innerWidth - m.offsetWidth - 8)) + 'px'; m.style.top = Math.max(4, Math.min(y, innerHeight - m.offsetHeight - 8)) + 'px';
}

let resizing = 0;
async function rename(t) {
  const name = await ask({ title: W.renameTitle, value: t.title, hint: W.automatic, ok: W.done });
  // Left as it was: it goes on being named automatically.
  if (name !== null && name !== t.title) say({ t: 'rename', tab: t.id, name: name.trim() });
}
// Closed at once, without a question; its program goes on for ten seconds, to come back with
// (§23.15), as on the Mac. Not shown meanwhile, nor until its service has closed it.
function close(t) {
  const { id, title } = t, l = serviceOf(t) ?? home, place = desk?.take(id);
  if (!desk && pane.id === id) leave();
  const seen = () => { clearTimeout(c.timer); closing.delete(id); merge(); show(); };
  const end = () => {
    clearTimeout(c.timer); c.ended = true;
    if (l.say({ t: 'shut', tab: id })) c.timer = setTimeout(seen, 15000); else { seen(); toast(W.notClosed(title), 3500); }
  };
  const c = { end, timer: setTimeout(end, 10000) };
  closing.set(id, c);
  merge(); show();
  toast(W.closed(title), 10000, [W.bringBack, () => {
    if (c.ended) return;
    seen();
    if (!state.tabs.some(t => t.id === id)) return toast(W.gone, 2500);
    if (desk) desk.put(id, place); else choose(id);
  }]);
}
// The page goes, or is not seen any more: now, then.
const endClosed = () => { for (const c of closing.values()) if (!c.ended) c.end(); };

// What was written, '' without a field; null: cancelled.
// act: in the tap itself, for what a browser allows only then.
function ask({ title, text, sample, value, hint, ok, bad, act }) {
  const d = $('ask'), field = d.querySelector('input'), [no, yes] = d.querySelectorAll('.two button');
  d.className = '';
  d.querySelector('h3').textContent = title;
  d.querySelector('p').textContent = text ?? ''; d.querySelector('pre').textContent = sample ?? '';
  field.hidden = value == null; field.value = value ?? ''; field.placeholder = hint ?? '';
  no.textContent = W.cancel; yes.textContent = ok; yes.className = bad ? 'bad' : '';
  no.onclick = () => d.close('');
  yes.onclick = act ?? null;
  d.returnValue = '';
  d.showModal();
  if (value != null) { field.focus(); field.select(); } else if (sample) yes.focus();
  return new Promise(done => { d.onclose = () => done(d.returnValue === 'yes' ? field.value : null); });
}
// One of several, by its number; null: none of them. A choice: its words, or [words, 'bad'].
function pick({ title, text, choices, cancel }) {
  const d = $('ask');
  d.className = 'several';
  d.querySelector('h3').textContent = title; d.querySelector('p').textContent = text ?? ''; d.querySelector('pre').textContent = ''; d.querySelector('input').hidden = true;
  let chosen = null;
  const all = [...choices.map((c, i) => { const [s, kind] = [c].flat(), b = el('button', kind ?? (i ? '' : 'first'), s); b.type = 'button'; b.onclick = () => { chosen = i; d.close(''); }; return b; })];
  const no = el('button', '', cancel ?? W.cancel); no.type = 'button'; no.onclick = () => d.close('');
  d.querySelector('.many').replaceChildren(...all, no);
  d.showModal();
  return new Promise(done => { d.onclose = () => done(chosen); });
}
$('view').addEventListener('click', e => {
  if (near(e) || e.target.closest('.doc')) return;
  if (e.target.closest('.past')) { const a = e.target.closest('a'); return a?.file ? follow(a, { rows: [a.file.said], index: 0, row: -1, column: 0, columns: 4000 }) : leads(a, e); }
  if (!e.target.closest('.sheet')) return;
  const { screen, hand } = pane, small = e.target.src;
  let a = small ? screen.named(e.target) : e.target.closest('a');
  // A name alone gives way to a program that takes clicks itself.
  if (a?.className === 'quiet' && hand.clicks) a = null;
  if (small) { viewer.open(W.loadingPicture); viewer.show(small, W.noPicture); }
  if (a?.file) follow(a, screen.around(...a.file.at, a.file.link), !!small);
  if (!small) leads(a, e);
  if (small || a || !getSelection().isCollapsed || tab()?.readOnly) return;
  const r = e.target.closest('.row'), c = hand.clicks && screen.cellAt(e.clientX, e.clientY);
  if (r?.answer) typing.direct(r.answer);
  else if (c) say({ t: 'click', stream: pane.stream, col: c.column, row: c.row });
});
// An address of the machine itself: what a program shows there (§22.12).
function near(e) {
  const a = e.target.closest('a[href^="http:"]');
  if (!a || !isNear(a.href)) return false;
  e.preventDefault();
  const { to, path } = place(a.href), d = e.target.closest('.doc') && front(), act = () => ports.visit((d ? d.host : tab()?.host) ?? null, to, path, d ? d.link : cur());
  if (a.said) ask({ title: W.leads, text: W.really(a.said, a.to), ok: W.openIt, act }); else act();
  return true;
}
$('view').addEventListener('auxclick', near);
function leads(a, e) {
  if (!a?.said) return;
  e.preventDefault();
  ask({ title: W.leads, text: W.really(a.said, a.to), ok: W.openIt, act: () => window.open(a.to, '_blank', 'noopener,noreferrer') });
}
const viewer = new Viewer($('picture'));

// MARK: Files (§22.11)

const apple = /Mac|iPhone|iPad/.test(navigator.platform);
const front = () => (desk ? desk.now?.file : stack.at(-1)) ?? null, opened = () => (desk ? [...docs.values()] : stack);
// Of a red host: it is connected on the Mac only.
const closedAt = (l, host) => !!l.hosts.find(h => h.name === host)?.readOnly;
const troubleAt = (l, why, host) => (W.why[why === 'connect' && closedAt(l, host) ? (l.server ? 'shut' : 'closed') : why] ?? (() => why))(host, l.mac);
const closed = host => closedAt(side(), host), trouble = (why, host) => troubleAt(side(), why, host);
Object.assign(page, {
  ask: question, wide, trouble, closed, troubleAt, closedAt, item, sizes, ahead: front, choose: pick,
  last: () => state.tabs.find(t => t.id === state.last) ?? null,
  open: openFile, view: (d, name, src) => { viewer.open(W.loadingPicture); viewer.show(src ?? name, W.noPicture, !!src); },
  connect: host => { if (host) say({ t: 'new', host, ...room() }); },
  side: () => showList($('app').classList.contains('away')), leave: leaveFile,
  copy: async s => { try { await navigator.clipboard.writeText(s); toast(W.copied, 1200); } catch { /* not allowed */ } },
  // Of a file: something about it is another now; it is not one that is shown as a page.
  changed: () => { if (desk) desk.draw(); showLatency(); files.look(); },
  done: d => { if (desk) desk.remove(desk.of(d.id), d.id); else leaveFile(d); },
  // Which services and machines there are to look at the files of, and the one that is.
  service: side, places, stay: () => { aside = null; },
  // instead: what turned out to be a folder; l: the service that it is of.
  folder: (host, path, instead, l = side()) => { if (desk || wide.matches) { if (instead) page.done(instead); } else if (stack.length || history.state?.tab) history.go(-stack.length - (history.state?.tab ? 1 : 0)); setSide('files'); showList(true); visit(l, host, path); },
});
const git = new Git({
  ...page, menu: dropMenu, toast, sure: ask, shown: () => (desk ? desk.now.on : pane.id),
  // One command about a repository, in a tab that goes with it; seen(id): it is there.
  // On a phone and a tablet it also goes when another is shown.
  opens: (host, git, seen) => { asked = { at: performance.now(), ends: seen ? null : git.args.slice(0, 2), act: id => seen?.(id) }; say({ t: 'new', host: host ?? undefined, git, ...room() }); },
}, $('git'));
const ports = new Ports({ ...page, toast, sure: ask, near: l => atHome && l === home, has: l => !key && l === home && !navigator.standalone }, $('ports'));
const files = git.files = ports.files = new Files({ ...page, menu: dropMenu, moved: () => { git.look(); ports.look(); } }, $('files')), ofDocs = { ...page, menu: dropMenu };
// Which service an open file of a computer's window is from, by its id: the window comes back as it was left.
const filed = { of: id => links.get(kept.get('filed', {})[id]) ?? null, set: (id, l) => { const m = kept.get('filed', {}); if (l && !l.home) m[id] = l.id; else delete m[id]; kept.set('filed', m); } };
// A file is of the service that was looked at when it was opened, and stays with it.
function docOf(p, reply, l = filed.of(idOf(p.host, p.path)) ?? side()) {
  const view = Object.create(state, Object.fromEntries(['hosts', 'mac', 'mark', 'server', 'online', 'lost', 'latency'].map(k => [k, { get: () => l[k] }])));
  const d = new Doc({
    ...ofDocs, state: view, ask: (m, patience, once) => l.question(m, patience, once), say: m => l.say(m), trouble: (why, host) => troubleAt(l, why, host), closed: host => closedAt(l, host),
    connect: host => { if (host) say({ t: 'new', host, ...room() }, l); }, list: (host, path, instead) => page.folder(host, path, instead, l),
  }, p, reply);
  d.link = l;
  if (desk) { docs.set(d.id, d); filed.set(d.id, l); }
  return d;
}

// over: the file with a link to this one; it is there again afterwards. l: the service it is of.
function openFile(p, over, reply, l = over?.link ?? side()) {
  if (!reply && isPicture(p.path)) return look(p, null, l);
  const id = idOf(p.host, p.path);
  if (desk) {
    const had = docs.get(id);
    if (!had) docOf(p, reply, l);
    desk.file(id);
    had?.go(p.line);
    return front()?.focus();
  }
  if (stack.at(-1)?.id === id) return stack.at(-1).go(p.line);
  if (!over) while (stack.length) stack.pop().end();
  const d = docOf(p, reply, l);
  stack.push(d); $('view').append(d.el); d.shown();
  if (!wide.matches) history.pushState({ ...history.state, files: stack.length }, '');
  if (upright.matches) state.over = false;
  if (document.activeElement?.matches('input, textarea')) document.activeElement.blur();
  show();
}
function leaveFile(d) {
  if (!wide.matches && history.state?.files) return history.back();
  stack.splice(stack.indexOf(d), 1); d.end();
  show(); keyboard.take();
}
// Large, over everything.
async function look(p, r, l = side()) {
  viewer.open(W.loadingPicture);
  r ??= await l.question({ t: 'file', host: p.host ?? undefined, path: p.path });
  if (!$('picture').open) return;
  if (r.name) viewer.show(r.name, W.noPicture); else viewer.failed(r.why ? troubleAt(l, r.why, p.host) : W.noPicture);
}
// A place in a terminal, or what stands in a conversation: the Mac knows which file that is.
// shown: a small picture of it is shown large already.
async function follow(a, at, shown) {
  const picture = shown || isPicture((a.file.said ?? a.textContent).replace(/:\d.*$/, '')), late = picture ? 0 : setTimeout(() => toast(W.opening), 300);
  if (picture && !shown) viewer.open(W.loadingPicture);
  const l = cur(), r = await l.question({ t: 'file', tab: pane.id, at });
  if (late) { clearTimeout(late); toast(''); }
  if (picture) { if ($('picture').open) r.name ? viewer.show(r.name, W.noPicture) : viewer.failed(W.noPicture); return; }
  if (r.why) return toast(troubleAt(l, r.why === 'missing' ? 'lost' : r.why, r.host), 2500);
  if (r.kind === 'folder') return page.folder(r.host ?? null, r.path, null, l);
  openFile({ host: r.host ?? null, path: r.path, line: r.line }, null, r, l);
}
// MARK: Settings (§23.12)

const setup = new Settings({
  ask: (m, patience, once) => home.question(m, patience, once), wide, toast, words: () => W, zh: () => W === words.zh, sure: async q => await ask(q) !== null,
  signOf: name => { const h = name === home.mac ? home.mark : home.hosts.find(h => h.name === name); return h ? sign(h) : null; },
  server: () => home.server, name: () => home.mac, open: host => { if (host) connect(host); }, when: at => when(at, W),
  // One of the network's services runs on the machine.
  member: id => !!id && (links.has(id) || id === home.id),
  // The colours, for somebody to choose from: each as four of a terminal; ours by night and by day.
  themes: () => { const four = t => { const c = t.colors.terminal; return [c.background, c.text, c.ansi[2], c.ansi[4]]; }, a = palettes.automatic; return [{ id: a.id, colors: four(themeOf(a.dark)), light: four(themeOf(a.light)) }, ...palettes.themes.map(t => ({ id: t.id, name: t.name, colors: four(t) }))]; },
  theme: name => (name == null ? picked() ?? palettes.automatic.id : own(name)), paint: paintBy,
  lang: () => kept.get('lang', ''), speak: l => { kept.set('lang', l); speak(itsLang); label(); shown = ''; show(); },
  computer, apple, ...chosen, sign, toast,
  scripts: () => home.scripts ?? [], script: (what, more) => home.say({ t: 'script', do: what, ...more }),
  machines: () => (home.mac ? [{ ...home.mark, name: home.mac, here: true }, ...home.hosts] : []),
  services: () => (home.mac ? all() : []), called, whereIs, markOf, how: howIs, deeds: withService, addService, version: l => net()?.known?.[l.id]?.version,
  updating: on => { renewing = on; }, renewed: renew, stopped: name => { for (const l of all()) l.end(); ended(W.sheet.stopped, W.sheet.stoppedText(name)); },
}, $('setup'));
$('setup').classList.toggle('small', computer);

// MARK: Agents and scripts (§24.5–§24.7)

// The text that is selected in a terminal, or in a conversation.
const selected = () => { const s = getSelection(), n = s.anchorNode, e = n?.nodeType === 1 ? n : n?.parentElement, p = !s.isCollapsed && e?.closest('.scroll') && panes().find(p => p.screen.scroll.contains(e)); return p ? p.screen.selected() : ''; };
agents = new Agents({
  links: () => all().filter(l => l.online), words: () => W, sheet: setup, show, toast, item, drop: (l, e) => dropMenu(l, e), choose, main,
  tab: id => state.tabs.find(t => t.id === id || t.id.toLowerCase() === id?.toLowerCase()), current: () => pane.id, link: linkOf, selected,
  // Above the keys, where they are.
  floor: () => $('under').getBoundingClientRect().top || $('view').getBoundingClientRect().bottom,
  put: t => { typing.look(tab(), true); typing.post(t, false, false); keyboard.take(); },
  copy: async (s, says) => { try { await navigator.clipboard.writeText(s); toast(says, 5000); } catch { /* not allowed */ } }, back: () => keyboard.take(),
}, $('asks'), $('hand'));

// MARK: Services that come and go (§23.14)

// Another service comes into the network, by the digits that are shown on its computer. The
// page carries what the two say to each other: first the digits there, for which that one says
// who it is; then the one that this page is from lets it in, and it takes that one's list.
function addService() {
  const S = W.sheet, found = el('div'), from = main();
  const url = setup.field(S.url, '', { hint: 'https://….ts.net', kind: 'url' }), digits = setup.field(S.digits, '', { hint: S.digitsHint, kind: 'numeric' });
  const post = async (at, body, patience = 12000) => { const r = await fetch(at + '/api/join', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body), signal: AbortSignal.timeout(patience) }); return r.json(); };
  const go = async () => {
    const code = digits.input.value.replace(/\D/g, ''), said = url.input.value.trim().replace(/\/+$/, '');
    let u = null;
    try { u = new URL(/^https?:\/\//i.test(said) ? said : 'https://' + said); } catch { /* Said below. */ }
    if (!said || !u) return (setup.says(S.notOurs), url.input.focus());
    if (code.length !== 6) return (setup.says(S.wrongDigits), digits.input.focus());
    setup.busy(true); setup.says('');
    const done = why => { if (setup.view === view) { setup.busy(false); setup.says(why ?? ''); } };
    // Its page is on the first of these that was free there.
    const places = u.port || u.protocol === 'http:' ? [u.origin] : [u.origin, ...[8443, 10443].map(p => `https://${u.hostname}:${p}`)];
    const ours = await Promise.all(places.map(p => post(p, {}, 5000).then(r => r.error === 'none', () => false))), at = places[ours.indexOf(true)];
    if (!at) return done(await fetch(places[0] + '/api/session', { mode: 'no-cors', signal: AbortSignal.timeout(5000) }).then(() => true, () => false) ? S.notOurs : S.unreachable);
    const it = await post(at, { code }).catch(() => ({ error: 'away' }));
    if (it.error || !it.ticket) return done(it.error === 'wrong' ? S.wrongDigits : it.error === 'none' ? S.noDigits : S.notAdded);
    // One that is by itself and yet in the list here was let in, and never heard of it: it is told now.
    if (!it.alone) return done(all().some(l => l.id && l.id.toLowerCase() === String(it.id).toLowerCase()) ? S.isHere : S.linked);
    const admit = again => from.question({ t: 'admit', key: it.key, id: it.id, name: it.name, again }, 20000, true);
    let let_in = await admit(false);
    if (let_in.why === 'taken out') {
      if (await ask({ title: S.wasOut(it.name), ok: S.rejoin }) === null) return done();
      let_in = await admit(true);
    }
    if (let_in.why || !let_in.records) return done(S.notAdded);
    const joined = await post(at, { ticket: it.ticket, records: let_in.records }).catch(() => ({ error: 'away' }));
    if (joined.error || !joined.records) return done(joined.error === 'linked' ? S.linked : S.notAdded);
    await from.question({ t: 'records', records: joined.records }, 20000, true);
    done();
    setup.done(); toast(S.added(it.name), 3000);
  };
  const view = { title: S.addTitle, body: [found, setup.head(''), url, digits], ok: { text: S.go, act: go } };
  setup.show(view);
  // The computers of the tailnet that are there, but for the services: one of them, for its address.
  from.question({ t: 'near' }, 15000, true).then(r => {
    const here = new Set((net()?.services ?? []).map(s => { try { return new URL(s.url).hostname; } catch { return ''; } }));
    const near = (r.near ?? []).filter(n => !here.has(new URL(n.url).hostname));
    if (!near.length || setup.view !== view) return;
    const rows = near.map(n => {
      const dot = el('i', 'radio'), row = setup.row('', n.name, S.systems[n.system] ?? '', () => { for (const x of rows) x.firstChild.classList.toggle('on', x === row); url.input.value = n.url; setup.says(''); digits.input.focus(); });
      row.prepend(dot);
      return row;
    });
    found.replaceChildren(setup.head(S.found), ...rows);
  });
}

// Where the tabs of a service go: before it is taken out of the network (`taking`), or before
// its machine is shut down. As the table on the Mac (`HubHandSheet`): what runs on the service's
// own machine stays there; what it keeps of other machines goes to a service that is there.
function moveOut(l, taking) {
  const S = W.sheet, its = state.tabs.filter(t => serviceOf(t) === l), far = t => !!t.host && !t.readOnly && !!t.hangs && t.hangs !== 'here';
  const own = its.filter(t => !far(t)), goOn = its.filter(t => far(t) && t.hangs !== 'ssh'), again = its.filter(t => far(t) && t.hangs === 'ssh');
  const to = all().filter(x => x.online && x !== l), devices = taking ? (net()?.devices ?? []).filter(d => String(d.by).toLowerCase() === l.id.toLowerCase()) : [];
  const head = (s, side) => { const h = setup.head(s); h.classList.add('with'); h.append(side); return h; };
  const choice = () => {
    const box = el('label', 'pick', S.moveTo), pick = el('select');
    for (const x of to) pick.append(new Option(called(x), x.home ? 'home' : x.id));
    pick.append(new Option(taking ? S.staysThere : S.notKept, ''));
    box.append(pick); box.pick = pick;
    return box;
  };
  const rows = (tabs, least = 4) => {
    // As in the table on the Mac: the machine, its sign, and what the tab is called where that says more.
    const row = t => { const name = t.host ?? called(l), r = setup.row('', name, t.title === name ? '' : t.title), mark = el('span', 'sign'); mark.append(sign(t.host ? { ...t, id: null } : markOf(l))); r.prepend(mark); return r; };
    return [...tabs.slice(0, least).map(row), ...(tabs.length > least ? [setup.note(S.more(tabs.length - least))] : [])];
  };
  const [a, b] = [choice(), choice()], along = el('input');
  along.type = 'checkbox'; along.checked = true;
  const all3 = el('label', 'pick', S.along); all3.prepend(along);
  const body = [
    ...(own.length ? [head(S.ownTabs, el('span', '', taking ? S.staysThere : S.endsThere)), ...rows(own)] : []),
    ...(goOn.length ? [head(S.goOn, a), ...rows(goOn)] : []),
    ...(again.length ? [head(S.again, b), ...rows(again)] : []),
    ...(devices.length ? [head(S.itsDevices, all3), ...devices.slice(0, 4).map(d => setup.row('', d.name))] : []),
  ];
  const go = async () => {
    const plan = [[goOn, a], [again, b]].flatMap(([tabs, c]) => { const x = c.pick.value === 'home' ? home : links.get(c.pick.value); return x ? tabs.map(t => [t, x]) : []; }), failed = [];
    setup.busy(true); setup.says('');
    for (const [t, x] of plan) { const why = await take(t, x, true); if (why) failed.push(`${t.title}：${why}`); }
    if (!failed.length && taking) {
      const by = all().find(x => x.online && x !== l), r = await by?.question({ t: 'expel', key: l.key, keep: along.checked ? [] : devices.map(d => d.key) }, 20000, true) ?? { why: 'away' };
      if (r.why) failed.push(S.notRemoved);
    }
    if (setup.view === view) setup.busy(false);
    if (failed.length) return setup.says(failed.join('\n'));
    setup.done();
  };
  const view = { title: taking ? S.removeTitle(called(l)) : S.moveTitle(called(l)), sign: sign({ ...markOf(l), hollow: isAway(l) }), body: its.length || devices.length ? body : [setup.note(S.keepsNone)], ok: taking || goOn.length || again.length ? { text: taking ? S.removeDo : S.moveDo, act: go } : null };
  setup.show(view);
}
// A password was asked for at its login: once, whether that is to go on.
function offer(t) {
  const box = $('offer'), h = t && !t.over && !t.away && t.key, no = kept.get('passwords', []);
  box.hidden = !h || no.includes(h);
  if (box.hidden) return;
  if (desk && box.parentNode !== pane.stage) pane.stage.append(box);
  if (box.of === t.id && box.lang === W) return;
  box.of = t.id; box.lang = W;
  const [text, not, yes] = box.children, never = () => { kept.set('passwords', [...kept.get('passwords', []), h]); };
  text.textContent = W.sheet.noPassword(h); not.textContent = W.sheet.no; yes.textContent = W.sheet.good; yes.disabled = false;
  not.onclick = () => { never(); show(); keyboard.take(); };
  yes.onclick = async () => {
    yes.disabled = true;
    const done = await byKey(t);
    yes.disabled = false;
    if (done) never();
    show(); keyboard.take();
  };
}

let toasting = 0;
// act: [words, what it does]: beside it.
function toast(s, time, act) {
  const t = $('toast');
  clearTimeout(toasting); t.replaceChildren(s); t.hidden = !s;
  if (act) { const b = el('button', '', act[0]); b.onclick = () => { toast(''); act[1](); }; t.append(b); }
  if (time) toasting = setTimeout(() => { t.hidden = true; }, time);
}

function setSide(side) {
  state.side = side; kept.set('side', side);
  $('app').classList.toggle('filing', side !== 'tabs'); $('files').dataset.side = side;
  for (const b of $('which').children) b.classList.toggle('on', b.dataset.side === side);
  if (desk) showList(state.over); else files.look();
}
for (const b of $('which').children) b.onclick = () => setSide(b.dataset.side);
document.addEventListener('keydown', e => {
  const taken = e.key === 'Escape' && !$('menu').hidden ? (showMenu(false), true)
    : desk && !$('app').hidden && !document.querySelector('dialog[open]') && (e.key === 'Escape' && state.over && !page.docked() ? (showList(false), true) : desk.key(e));
  // Neither the program's nor the browser's.
  if (taken || saves(e)) { e.preventDefault(); e.stopImmediatePropagation(); }
}, true);
const saves = e => { const d = front(); if (!d || e.code !== 'KeyS' || !(apple ? e.metaKey : e.ctrlKey) || e.shiftKey || e.altKey) return false; if (!e.repeat) d.save(); return true; };
$('more').onclick = () => showMenu($('menu').hidden);

// MARK: Pairing

// The server that this page is of; '': a Mac.
let from = '';
function askToPair() {
  setup.close(); $('app').hidden = true; $('pair').hidden = false; $('pair').querySelector('form').hidden = false;
  $('pair').querySelector('h1').textContent = W.pair;
  $('how').textContent = from ? W.howThere(from) : W.how; $('wrong').textContent = ''; $('others').replaceChildren();
  const installed = navigator.standalone || !matchMedia('(display-mode: browser)').matches;
  $('home').textContent = installed ? '' : computer ? W.install : W.home;
}
function offline() {
  home.lost = true;
  $('app').hidden = false; $('pair').hidden = true;
  show();
}
// There is nothing more to see here.
function ended(title, text) {
  clearTimeout(starting);
  askToPair(); $('pair').querySelector('form').hidden = true;
  $('pair').querySelector('h1').textContent = title; $('how').textContent = text; $('home').textContent = '';
}
// The service is on another machine now, with a page of its own.
function hasMoved(url) {
  ended(W.moved, W.movedText); $('home').textContent = url;
  const b = el('button', 'act', W.goThere);
  b.onclick = () => { location.href = url; };
  $('others').replaceChildren(b);
}

const deviceName = () => /iPad/.test(navigator.userAgent) || (/Macintosh/.test(navigator.userAgent) && navigator.maxTouchPoints > 1) ? 'iPad'
  : /iPhone/.test(navigator.userAgent) ? 'iPhone' : /Android/.test(navigator.userAgent) ? 'Android' : /Macintosh/.test(navigator.userAgent) ? 'Mac' : /Windows/.test(navigator.userAgent) ? 'Windows' : /Linux/.test(navigator.userAgent) ? 'Linux' : 'Browser';

let pairing = false;
async function pair() {
  const code = $('code').value;
  if (code.length !== 6 || pairing) return;
  pairing = true;
  try {
    // With its key it is a member of the network that this service is in (§23.14).
    const mine = await myKey();
    const a = await fetch('/api/pair', { method: 'POST', body: JSON.stringify({ code, name: deviceName(), id: device, key: mine?.line }) });
    const said = await a.json().catch(() => ({}));
    if (a.ok) { if (said.key) { kept.set('key', key = said.key); picturesFrom(picture); } $('code').blur(); $('pair').hidden = true; for (const l of all()) l.connect(); return; }
    $('wrong').textContent = said.error === 'wrong' ? W.wrong : from ? W.noneThere : W.none;
  } catch { $('wrong').textContent = W.failed; } finally { pairing = false; $('code').value = ''; }
}
// As they are shown they have a space in the middle, and may be copied with more than that.
const typed = e => {
  const f = $('code'), code = f.value.normalize('NFKC').replace(/\D/g, '').slice(0, 6);
  if (e.isComposing) return;
  if (f.value !== code) f.value = code;
  $('wrong').textContent = ''; pair();
};
for (const k of ['input', 'compositionend']) $('code').addEventListener(k, typed);
$('pair').querySelector('form').addEventListener('submit', e => { e.preventDefault(); pair(); });

// MARK: Start

// What does not change but with the language.
function label() {
  typing.name(); $('picture').querySelector('button').ariaLabel = W.closeIt; $('add').ariaLabel = W.add; $('gear').ariaLabel = W.sheet.settings; $('scripts').title = $('scripts').ariaLabel = W.agent.scripts; $('direct').ariaLabel = W.terminal; $('side').ariaLabel = W.list; $('again').textContent = W.again;
  $('which').children[0].textContent = W.all; $('which').children[1].textContent = W.files; $('which').children[3].textContent = W.ports.title; git.draw(); ports.draw();
}

let starting = 0, labelled = false;
async function start() {
  const s = await home.session();
  clearTimeout(starting);
  if (!s) {
    // It is away. The others of its network are there all the same.
    if (!labelled) { labelled = true; speak(itsLang = kept.get('speaks', '')); label(); setSide(state.side); }
    offline(); starting = setTimeout(start, 3000);
    for (const l of links.values()) l.connect();
    return;
  }
  home.lost = false;
  speak(itsLang = s.lang); kept.set('speaks', s.lang);
  from = s.server ?? '';
  labelled = true; label(); setSide(state.side);
  // The width of a cell is that of the font.
  await Promise.all([document.fonts.load('12px Term'), document.fonts.load('700 12px Term')]).catch(() => {});
  // Scanned, or opened from the terminal that shows them: with the digits (§23.12).
  const digits = /^#(\d{6})$/.exec(location.hash)?.[1];
  if (digits) history.replaceState(null, '', '/');
  if (!s.paired) { refused(s); if (digits) { $('code').value = digits; pair(); } return; }
  $('pair').hidden = true;
  for (const l of all()) l.connect();
}
addEventListener('pageshow', e => { if (e.persisted) for (const l of all()) l.connect(); });
// As the network was when this page was last here.
if (network) joined(null, true); else picturesFrom(key ? picture : null);
if ('serviceWorker' in navigator) navigator.serviceWorker.register('/sw.js').catch(() => {});
start();
