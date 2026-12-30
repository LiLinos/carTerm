// carTerm on a phone (technical-design.md §21): the Mac's tabs, and what one of them shows.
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
import { Sheet } from './sheet.js';

const words = {
  zh: {
    colon: '：',
    waiting: '在等你', others: '其他标签页', all: '标签页', here: '设备上开的', macs: 'Mac 上的', readOnly: '只能看', ms: n => `${n} ms`,
    reconnecting: '正在重新连接…', noTabs: m => `${m} 上没有打开的标签页`,
    hub: '后台', off: '没开', lost: '连不上', cannot: m => `连不上 ${m}`, hubOff: '后台在它上面。如果它关机了，会话已经断开，开机后要重新打开。', itsOff: '它可能关机了，或者在睡眠。', last: t => `上次连上：${t}`, tailscale: '这边的 Tailscale 也要开着', instead: m => `去看 ${m}`, toHub: m => `回到 ${m}`, stranger: m => `${m} 还不认识这台设备，过一会儿再试`,
    moved: '后台换了机器', movedText: '以后用新地址打开。在那里再配对一次，主屏幕上的图标也要重新添加。', goThere: '打开新地址',
    pick: '从左边选一个标签页', gone: '这个标签页已经关闭', loading: '正在取画面…', fetching: '正在取更早的内容…', begins: '对话从这里开始', compacted: '对话在这里压缩过',
    loadingPicture: '正在取图片…', noPicture: '这张图片显示不了',
    width: '长行', fold: '在这里折行', likeMac: '和 Mac 一样', size: '字号', numbers: '行号和时间',
    start: '从左上角的列表里选一个标签页，或者点 + 新开一个', takeOut: '从这个窗口拿掉', right: '向右分屏', down: '向下分屏',
    find: '搜索', previous: '上一处（Shift+回车）', next: '下一处（回车）', endFind: '关闭（Esc）', nothing: '无匹配', exit: c => `退出 ${c}`, minutes: (m, s) => `${m} 分 ${s} 秒`,
    install: '想要没有地址栏的窗口：在 Chrome 或 Edge 里点地址栏右边的“安装”，以后从装好的应用打开。',
    hosts: '机器', list: '标签页列表', terminal: '终端', add: '新建标签页', rename: '改名…', renameTitle: '标签页的名字', automatic: '留空则自动取名', again: '重新连接', copy: '复制标签页', close: '关闭标签页',
    closing: t => `关闭“${t}”？`, ends: '里面正在运行的程序会结束。', leads: '打开这个网址？', really: (said, to) => `文字写的是：${said}\n实际通向：${to}`, openIt: '打开', cancel: '取消', done: '完成', closeIt: '关闭',
    write: '输入，写好再发送', send: '发送并回车', only: '只打进去，不回车', paste: '粘贴', keyboard: '键盘', hideKeyboard: '收起键盘',
    keys: { escape: '退出', tab: 'Tab', ctrl: 'Control', shift: 'Shift', arrows: '方向键', enter: '回车', detach: '断开 tmux 会话' },
    pair: '配对这台设备', how: '在 Mac 上打开 carTerm 的 设置 ▸ 网页访问，点“配对新设备”，把那里显示的 6 位数字输入到这里。', howThere: m => `在 ${m} 上运行 carterm pair，把那里显示的 6 位数字输入到这里。装了 carTerm 的 Mac 也能给出数字：设置 ▸ 网页访问 ▸ 配对新设备。`,
    wrong: '数字不对，再看一下', none: '这组数字已经失效，请在 Mac 上再点一次“配对新设备”', noneThere: '这组数字已经失效，请再运行一次 carterm pair', failed: '没有连上，请再试一次',
    home: '想要没有地址栏的整屏画面：先点分享按钮，选“添加到主屏幕”，再从主屏幕的图标打开并配对。图标和浏览器要各配对一次。',
    locale: 'zh-CN', month: 'long', files: '文件', justNow: '刚刚', minutesAgo: n => `${n} 分钟前`, today: t => `今天 ${t}`, yesterday: t => `昨天 ${t}`,
    drafts: '没保存的改动', folder: '这个文件夹', empty: '空文件夹', onlyHidden: '只有隐藏文件', notAll: (n, all) => `只列出前 ${n} 个，一共 ${all} 个`, hidden: '显示隐藏文件', toTab: '回到标签页所在的文件夹',
    connect: h => `连接 ${h}`, retry: '再试一次', opening: '正在打开…', back: '返回', change: '修改', more: '更多', save: '保存', saving: '正在保存…', unsaved: '未保存', undo: '撤销', redo: '重做', lower: '收起键盘',
    set: '排版', plain: '原文', toStart: '到开头', toEnd: '到末尾', copyPath: '复制路径', showInList: '在文件列表里显示', copied: '已复制',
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
      history: '提交历史', earlier: '更早的提交…', none: '还没有提交', changed: n => `改动了 ${n} 个文件`, unchanged: '没有文件改动', whole: '完整差异', copyHash: '拷贝哈希', unreadable: '读不到这次提交的详情', diff: '看差异',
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
      settings: '设置', look: '外观', theme: '配色', language: '语言', asDevice: '跟随这台设备', devices: '配对过的设备', thisOne: '这台设备', connected: '正连着', part: '移除', pairNew: '配对新设备…', runsOn: '运行在', sessions: n => `${n} 个会话`, version: '版本',
      check: '检查更新', checking: '正在检查…', newest: '已是最新', isNew: v => `有新版本 ${v}`, update: '更新', updating: v => `正在更新到 ${v}…`,
      stopIt: '停止并删掉后台…', stopTitle: m => `停止并删掉 ${m} 上的后台？`, stopText: n => (n ? `${n} 个会话会结束。` : '') + '机器列表和设置留在那台机器上。', stopDo: '停止并删掉', stopped: '后台已经删掉', stoppedText: m => `要再用，在 ${m} 上重新安装。`,
      macHub: '更新和停止都在 Mac 上做。', notMac: '只改网页，Mac 上的 carTerm 不变。',
      partTitle: n => `移除“${n}”？`, partText: '它要重新配对才能再打开。', partMe: '这是你正在用的设备，移除后要重新配对。',
      openThere: '在新设备的浏览器里打开', enterThere: '输入这 6 位数字', fiveMinutes: '5 分钟内有效', noWay: '后台那台机器上还没有打开 Tailscale。打开以后，在新设备的浏览器里输入这 6 位数字。',
      addMachine: '添加机器', connect: '连接', settingsOf: '设置…', address: '地址', noAddress: '先填地址', name: '名称', nameHint: '不填就用地址', color: '颜色', colors: { auto: '自动', red: '红', orange: '橙', yellow: '黄', green: '绿', blue: '蓝', purple: '紫' }, ifNeeded: '需要时再填',
      others: '备用地址', othersHint: '连不上时依次试', through: '经过', direct: '不经跳板机', pick: '选择', command: '命令', shell: '登录 shell', noTmux: '不用', password: '密码在接下来的终端里输入，不会存下来。', port: '端口', user: '用户', userHint: '默认', proxy: '代理', onMac: '在 Mac 上改', lang: '语言', noLang: '不设置',
      pages: { reach: '连接', look: '外观', start: '启动' }, asPage: '跟随网页', ofConfig: m => `地址写在 ${m} 的 ~/.ssh/config 里，在那里改。`,
      red: '红色是生产机，网页上只能看。', redMac: '红色是生产机，网页上只能看，要改回来得在 Mac 上。', locked: '红色的机器在 Mac 上改。', noRed: n => `“${n}”不再是红色？`, noRedText: '网页上就能在它上面打字、改文件了。', noRedDo: '改掉',
      dropIt: '从列表删除…', drop: n => `从列表删除“${n}”？`, dropText: '开着的标签页不受影响。', dropDo: '删除',
      themes: { carterm: '自动', 'carterm-dark': 'carTerm 深色', 'carterm-light': 'carTerm 浅色', mac: '跟随 Mac' },
      noPassword: h => `以后登录 ${h} 不用密码？`, no: '不用', good: '好', nowKey: h => `以后登录 ${h} 不用密码了`,
      why: { closed: m => `先在 ${m} 上打开 carTerm`, none: () => '没有得到回答，请再试一次', away: m => `连不上 ${m}` },
    },
  },
  en: {
    colon: ': ',
    waiting: 'Waiting for you', others: 'Other tabs', all: 'Tabs', here: 'Opened on a device', macs: 'On the Mac', readOnly: 'view only', ms: n => `${n} ms`,
    reconnecting: 'Reconnecting…', noTabs: m => `No tabs are open on ${m}`,
    hub: 'Service', off: 'Off', lost: 'Unreachable', cannot: m => `${m} cannot be reached`, hubOff: 'The service runs on it. If it was shut down, the sessions have ended and must be opened again once it is on.', itsOff: 'It may be off or asleep.', last: t => `Last reached: ${t}`, tailscale: 'Tailscale must be on here as well', instead: m => `Go to ${m}`, toHub: m => `Back to ${m}`, stranger: m => `${m} does not know this device yet; try again in a while`,
    moved: 'The service has moved', movedText: 'From now on, open it at its new address. Pair again there, and add the icon to the Home Screen again.', goThere: 'Open the new address',
    pick: 'Choose a tab on the left', gone: 'This tab has been closed', loading: 'Getting the screen…', fetching: 'Getting what came before…', begins: 'The conversation begins here', compacted: 'The conversation was compacted here',
    loadingPicture: 'Getting the picture…', noPicture: 'This picture cannot be shown',
    width: 'Long lines', fold: 'Fold them here', likeMac: 'Same as on the Mac', size: 'Text size', numbers: 'Line numbers and times',
    start: 'Choose a tab from the list at the top left, or click + for a new one', takeOut: 'Remove from this window', right: 'Split right', down: 'Split down',
    find: 'Find', previous: 'Previous (Shift+Return)', next: 'Next (Return)', endFind: 'Close (Esc)', nothing: 'No matches', exit: c => `exit ${c}`, minutes: (m, s) => `${m} min ${s} s`,
    install: 'For a window without the address bar: in Chrome or Edge, click “Install” at the right end of the address bar, then open the installed app.',
    hosts: 'Machines', list: 'List of tabs', terminal: 'Terminal', add: 'New tab', rename: 'Rename…', renameTitle: 'Name of the tab', automatic: 'Empty: named automatically', again: 'Reconnect', copy: 'Duplicate tab', close: 'Close tab',
    closing: t => `Close “${t}”?`, ends: 'The program running in it will end.', leads: 'Open this address?', really: (said, to) => `The text says: ${said}\nIt leads to: ${to}`, openIt: 'Open', cancel: 'Cancel', done: 'Done', closeIt: 'Close',
    write: 'Write here, then send', send: 'Send, with Return', only: 'Type it, without Return', paste: 'Paste', keyboard: 'Keyboard', hideKeyboard: 'Hide keyboard',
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
      settings: 'Settings', look: 'Appearance', theme: 'Colors', language: 'Language', asDevice: 'Same as this device', devices: 'Paired devices', thisOne: 'This device', connected: 'Connected', part: 'Remove', pairNew: 'Pair a new device…', runsOn: 'Runs on', sessions: n => `${n} ${n === 1 ? 'session' : 'sessions'}`, version: 'Version',
      check: 'Check for updates', checking: 'Checking…', newest: 'Up to date', isNew: v => `${v} is available`, update: 'Update', updating: v => `Updating to ${v}…`,
      stopIt: 'Stop and remove the service…', stopTitle: m => `Stop and remove the service on ${m}?`, stopText: n => (n ? `${n} ${n === 1 ? 'session' : 'sessions'} will end. ` : '') + 'The machines and settings stay on that computer.', stopDo: 'Stop and Remove', stopped: 'The service has been removed', stoppedText: m => `To use it again, install it on ${m} once more.`,
      macHub: 'It is updated and stopped on the Mac.', notMac: 'Only for the page. carTerm on the Mac stays as it is.',
      partTitle: n => `Remove “${n}”?`, partText: 'It must be paired again to come back.', partMe: 'This is the device you are using. It must be paired again afterwards.',
      openThere: 'In the browser of the new device, open', enterThere: 'and enter these 6 digits', fiveMinutes: 'Valid for 5 minutes', noWay: 'Tailscale is not on yet on the machine with the service. Once it is, enter these 6 digits in the browser of the new device.',
      addMachine: 'Add a machine', connect: 'Connect', settingsOf: 'Settings…', address: 'Address', noAddress: 'Enter an address first', name: 'Name', nameHint: 'Empty: the address', color: 'Color', colors: { auto: 'Automatic', red: 'Red', orange: 'Orange', yellow: 'Yellow', green: 'Green', blue: 'Blue', purple: 'Purple' }, ifNeeded: 'Only if needed',
      others: 'Others', othersHint: 'Tried when that fails', through: 'Through', direct: 'No jump host', pick: 'Choose', command: 'Command', shell: 'Login shell', noTmux: 'Not used', password: 'The password is entered in the terminal that opens next, and is not stored.', port: 'Port', user: 'User', userHint: 'Default', proxy: 'Proxy', onMac: 'Changed on the Mac', lang: 'Language', noLang: 'Not set',
      pages: { reach: 'Connection', look: 'Appearance', start: 'Startup' }, asPage: 'Same as the page', ofConfig: m => `Its address is in ~/.ssh/config on ${m} and is changed there.`,
      red: 'Red marks a production machine: view only on the page.', redMac: 'Red marks a production machine: view only on the page. Only the Mac can change that back.', locked: 'Red machines are changed on the Mac.', noRed: n => `“${n}” no longer red?`, noRedText: 'The page can then type in it and change its files.', noRedDo: 'Change',
      dropIt: 'Remove from the list…', drop: n => `Remove “${n}” from the list?`, dropText: 'Its open tabs stay.', dropDo: 'Remove',
      themes: { carterm: 'Automatic', 'carterm-dark': 'carTerm Dark', 'carterm-light': 'carTerm Light', mac: 'Same as the Mac' },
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

// Where this page looks (§23.11): the machine with the service, which it is from (null), or one
// that has terminals of its own as well, the user's Mac: { id, name, url, shape, color }. The
// service says which there are.
let machines = kept.get('machines', []), there = null;
// What this device is known by there: made here, and the service only ever sees what it hashes to.
const mine = (() => {
  let k = kept.get('own', '');
  if (!k) kept.set('own', k = btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(32)))).replace(/[+/=]/g, c => ({ '+': '-', '/': '_' })[c] ?? ''));
  return k;
})();
// And at `localhost`, where a cookie would go to other users' pages too: what it was given (§23.12).
let key = kept.get('key', '');
const atHome = /^(localhost|127\.[\d.]+|\[::1\])$/.test(location.hostname);
const base = () => there?.url ?? location.origin, keyFor = m => (m ? mine : key), withKey = m => (keyFor(m) ? { headers: { Authorization: 'Bearer ' + keyFor(m) } } : {});
// Known of each machine by itself.
const own = k => (there ? `${k}@${there.id}` : k);
const comesFrom = () => { const m = there; picturesFrom(keyFor(m) && (name => fetch(`${m?.url ?? ''}/api/picture/${name}`, withKey(m)))); };
comesFrom();

if (computer) Screen.high = 1.32;
const state = {
  // mac: the name of the machine it looks at, and its sign; server: all of its tabs are alike.
  tabs: [], hosts: [], mac: kept.get('mac', ''), mark: kept.get('mark', null), server: false, latency: null, online: false,
  // It has not answered for a while.
  lost: false,
  // Lines longer than this screen: folded, or all as on the Mac, in small letters (§21.4).
  view: kept.get('view', 'fold'), size: kept.get('size', computer ? 13 : phone ? 12 : short < 800 ? 16 : 15),  // A point is smaller on an iPad mini.
  // The times and the numbers beside the lines, on a computer (§22.10).
  numbers: kept.get('numbers', true),
  // The list on a tablet: beside the terminal, as it was left; upright, and on a computer, over it, only to choose.
  beside: kept.get('list', true), over: false,
  // The tabs in this device's own order, by their ids (§21.9); the one whose menu is open.
  order: kept.get(own('order'), []), held: null,
  // Of single tabs: what was chosen for a full-screen program; the size of text it was given by
  // two fingers.
  views: new Map(), zooms: new Map(),
  // What the list shows: the tabs, the files, git or ports; the tab that was looked at last (§22.11).
  side: kept.get('side', 'tabs'), last: null,
};
if (computer) state.over = state.side !== 'tabs' && kept.get('docked', false);

// peer: what the Mac knows this page by, also after its line was cut: it goes on from the `got`th
// message then (§23.8). life: another one, and nothing of the one before counts.
let peer = '', got = 0, life = 0;
// renewing: the service is becoming a new version, and this page with it. itsLang: what the service speaks.
// renewed: it has, and what was open is opened again.
let renewing = false, itsLang = '', renewed = (() => { try { const r = sessionStorage.getItem('renewed'); sessionStorage.removeItem('renewed'); return !!r; } catch { return false; } })();
let ws = null, last = null, silent = 0, tries = 0, retry = 0, pinger = 0, order = Promise.resolve(), away = 0, keyboard = null;
const say = m => { if (ws?.readyState !== 1) return false; if (m.t === 'new') m.light = day.matches; ws.send(JSON.stringify(m)); return true; };

// MARK: The terminals

// pane: the one that is typed in; on a phone and a tablet the only one.
let pane = null;
const page = {
  computer, phone, kept, state, layout: { get: () => kept.get(own('desk'), {}), set: v => kept.set(own('desk'), v) }, say, room, show, words: () => W, lit: c => lit(c), tab: id => (id?.startsWith('file:') ? docs.get(id) ?? (page.open ? docOf(placeOf(id)) : { id, title: nameOf(placeOf(id).path), file: true, loose: true }) : state.tabs.find(t => t.id === id)),
  drawn: p => { if (p === pane) keyboard.place(); },
  // What only the window of a computer needs.
  front: p => { pane = p; keyboard?.to(p.screen); }, take: () => keyboard.take(), list: showList, listed: () => state.over,
  docked: () => state.over && state.side !== 'tabs', forget: id => { docs.get(id)?.end(); docs.delete(id); },
  sign, end: t => signs(t), menu: tabMenu, close, reconnect: t => say({ t: 'reconnect', tab: t.id }),
  add: (like, r) => say({ t: 'new', like, ...(r ?? room(pane)) }),
  icons: {
    side: () => svg('0 0 16 13', '', ['rect', { x: .8, y: .8, width: 14.4, height: 11.4, rx: 2.2 }], ['path', { d: 'M6 .8v11.4M2.8 3.6h1.4M2.8 5.8h1.4' }]),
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
  words: () => W, wide, lost: cut, moved: () => pane.screen.later(), risen: () => keyboard.gone(),
});
keyboard = new Keyboard({
  screen: pane.screen, kept: kept, key: k => typing.say({ t: 'key', key: k }), text: t => typing.direct(t),
  may: () => { const t = tab(); return !!t && !t.readOnly && !t.over && !front() && !$('app').hidden && !document.querySelector('dialog[open]'); },
});
// Safari enlarges the whole page otherwise, whatever the style sheet says.
document.addEventListener('gesturestart', e => e.preventDefault());
setInterval(() => { if (state.online && !document.hidden) for (const p of panes()) if (p.id) { p.talk.look(); p.lay(); } }, 500);

// MARK: The connection

function connect() {
  clearTimeout(retry);
  if (document.hidden || (ws && ws.readyState < 2)) return;
  // A computer that is off refuses nothing, it only never answers.
  silent ||= setTimeout(() => { state.lost = true; show(); for (const d of opened()) d.draw(); }, 8000);
  // A page can say nothing else to a server when it opens a line.
  const s = ws = new WebSocket(base().replace(/^http/, 'ws') + '/ws' + (peer && `?peer=${peer}&got=${got}`), keyFor(there) ? ['carterm', keyFor(there)] : []);
  last = s;
  s.binaryType = 'arraybuffer';
  // A phone that has just woken may wait long for an old network.
  const patience = setTimeout(() => s.readyState === 0 && s.close(), 6000);
  s.onopen = () => {
    clearTimeout(patience); answered();
    tries = 0; state.online = true; state.lost = false; lastHeard = performance.now();
    ping(); clearInterval(pinger); pinger = setInterval(ping, 5000);
    show();
  };
  s.onmessage = m => {
    if (s !== ws) return;
    lastHeard = performance.now();
    const said = typeof m.data === 'string' && JSON.parse(m.data), mine = life;
    if (said.t === 'hello') return hello(said);
    got++;
    if (said) return heard(said, mine);
    const b = new Uint8Array(m.data);
    order = order.then(() => { if (mine === life) return of(b[1])?.bytes(b, () => mine === life); }).catch(e => console.error(e));
  };
  s.onclose = async () => {
    clearTimeout(patience);
    if (s !== ws) return;
    ws = null; state.online = false; state.latency = null; clearInterval(pinger);
    lose();
    if (document.hidden) return;
    // Not let in any more? Refused and unreachable look the same from here.
    const known = await session();
    if (s !== last) return;
    if (known && !known.paired) return refused(known);
    clearTimeout(retry);
    retry = setTimeout(connect, Math.min(8000, 300 * 2 ** tries++));
    show();
  };
}

function answered() { clearTimeout(silent); silent = 0; }

function renew() { try { sessionStorage.setItem('renewed', '1'); } catch { /* it only is not shown again */ } location.reload(); }
// The first thing said on a line: the Mac goes on where this page was, or does not know it any more.
function hello(m) {
  peer = m.peer;
  if (renewing) return renew();
  if (!m.resumed) {
    got = 0; life++;
    typing.cut();
    for (const p of panes()) p.again();
    askAgain();
    return;
  }
  // What was said just before the line was cut may not have arrived.
  for (const p of panes()) p.resume(m.opens);
  for (const n of m.opens) if (!of(n)) say({ t: 'close', stream: n });
  settled = number;
  askAgain();
}
// What the Mac is asked about files (§22.11). Not answered when the line is cut, it is asked again:
// each may be asked twice.
const questions = new Map();
let questioned = 0;
// once: it changes something, and is not asked twice; whether it was done, who asked has to see.
function question(m, patience = 40000, once = false) {
  return new Promise(done => {
    const n = ++questioned, q = { m: { ...m, n }, once, wait: 0, end: r => { clearTimeout(q.wait); questions.delete(n); done(r); } };
    q.wait = setTimeout(() => q.end({ why: state.online ? 'none' : 'away' }), patience);
    questions.set(n, q);
    if (!say(q.m) && once) q.end({ why: 'away' });
  });
}
function askAgain() {
  // What was answered meanwhile comes now.
  for (const q of questions.values()) if (q.once) { clearTimeout(q.wait); q.wait = setTimeout(() => q.end({ why: 'none' }), 3000); } else say(q.m);
  for (const d of opened()) { d.flush(true); d.draw(); }
  files.look();
}
// Typed, and nobody has said that it arrived: known when the line is there again, or it takes too long.
let losing = 0, settled = 0;
function lose() { clearTimeout(losing); losing = setTimeout(() => { if (!state.online) typing.cut(); }, 3000); }

// A browser waits long for the other end to agree that the line is closed.
function cut() { const s = ws; s?.close(); s?.onclose?.(); }

let sent = 0, number = 0, lastHeard = 0;
function ping() {
  // Nothing heard since the last but one: this connection is dead, whatever the browser thinks.
  if (sent && performance.now() - lastHeard > 11000) return cut();
  sent = performance.now(); say({ t: 'ping', n: ++number, got });
}

async function session() {
  try {
    const a = await fetch(base() + '/api/session', { ...withKey(there), cache: 'no-store', signal: AbortSignal.timeout?.(6000) });
    return a.ok ? await a.json() : null;
  } catch { return null; }
}

// The terminal that a stream is for.
const of = stream => panes().find(p => p.stream === stream);
function heard(m, mine) {
  // In their order with the bytes.
  const then = act => { order = order.then(() => { const p = mine === life && of(m.stream); if (p) act(p); }); };
  switch (m.t) {
    case 'tabs':
      // A service by itself says it in no language.
      for (const t of m.tabs) for (const k of ['words', 'broken']) if (t[k]) t[k] = W.said[t[k]] ?? t[k];
      Object.assign(state, { tabs: m.tabs, hosts: m.hosts, mac: m.mac, mark: m.mark, server: !!m.server });
      if (!there) { kept.set('mac', m.mac); kept.set('mark', m.mark); if (!m.server && machines.length) heardOf([]); }
      state.looks = m.colors;
      paintAll();
      $('app').hidden = false; $('pair').hidden = true;
      desk?.sync();
      show();
      for (const p of panes()) p.lay();
      if (isNew) { isNew = false; begin(); }
      if (renewed) { renewed = false; setup.settings(); }
      if (state.held && ![...state.tabs, ...state.hosts].some(t => (t.id ?? t.name) === state.held) && state.held !== state.mac) showMenu(false);
      break;
    case 'machines': if (!there) heardOf(m.list); break;
    case 'screen': then(p => { p.picture = m; }); break;
    case 'commands': then(p => p.commands(m)); break;
    case 'gone': if (desk) desk.gone(m.stream); else if (m.stream === pane.stream) leave(pane.id === shut ? undefined : W.gone); break;
    case 'opened': if (asked && performance.now() - asked.at < 20000) { asked.act(m.tab); if (!desk) { passed(m.tab); passing = { id: m.tab, ends: asked.ends }; } asked = null; } if (desk) { tuck(); desk.opened(m.tab, m.stream); keyboard.take(); } else choose(m.tab); break;
    case 'doors': ports.told(m.list); break;
    case 'git': case 'ports': case 'port': case 'folder': case 'file': case 'saved': case 'machine': case 'keep': case 'drop': case 'settings': case 'set': questions.get(m.n)?.end(m); break;
    case 'past': for (const p of panes()) p.talk.heard(m); break;
    case 'typed': typing.answered(m.n, m.ok); break;
    // After all that this page had missed.
    case 'pong': if (settled && m.n >= settled) { settled = 0; typing.cut(); } if (m.n === number) { kept.set(own('seen'), Math.round(Date.now() / 1000)); state.latency = Math.round(performance.now() - sent); showLatency(); } break;
  }
}

let shut = null;
// A tab for a diff: asked for just now, and on its way; and the one that a phone or a tablet
// shows, which ends when another is shown: at once, or (`ends`) if one of these is its last line.
let asked = null, passing = null;
function passed(id) {
  if (!passing || passing.id === id) return;
  if (!passing.ends || passing.ends.some(t => pane.stage.querySelector('.sheet')?.textContent.trimEnd().endsWith(t))) say({ t: 'shut', tab: passing.id });
  passing = null;
}

// Just opened, or turned to another machine.
let isNew = true;
// On a computer there is a terminal to type in, as in any other: not a page that says how to get one.
function begin() {
  if (!desk || desk.areas.some(a => a.tabs.length)) return;
  pane.none.textContent = '';
  say({ t: 'new', ...room() });
}

// MARK: Machines (§23.11)

function heardOf(list) {
  if (JSON.stringify(machines = list) !== JSON.stringify(kept.get('machines', []))) { kept.set('machines', list); show(); }
  around();
}
// Whether they are on, only they can say.
const isOn = new Map();
function around() {
  if (document.hidden || there) return;
  for (const m of machines) fetch(m.url + '/api/session', { ...withKey(m), cache: 'no-store', signal: AbortSignal.timeout?.(5000) }).then(a => a.ok, () => false).then(on => { if (isOn.get(m.id) !== on) { isOn.set(m.id, on); show(); } });
}
setInterval(around, 15000);
// This page is not let in.
function refused(s) {
  if (!there) return s.moved ? hasMoved(s.moved) : askToPair();
  toast(W.stranger(there.name), 4000);
  turn(null);
}

// The page goes to another one, null: back to that with the service. What it had of this one stays there.
function turn(to) {
  if (to?.id === there?.id) return;
  for (const d of opened()) d.flush();
  say({ t: 'bye' });
  part(); clearTimeout(retry); clearTimeout(losing); typing.cut();
  last = null; peer = ''; got = 0; life++; sent = settled = tries = 0;
  for (const q of [...questions.values()]) q.end({ why: 'none' });
  while (stack.length) stack.pop().end();
  for (const d of docs.values()) d.end();
  docs.clear();
  if (!desk && pane.id) leave();
  there = to;
  comesFrom();
  Object.assign(state, { tabs: [], hosts: [], mac: to?.name ?? kept.get('mac', ''), mark: to ?? kept.get('mark', null), server: false, lost: false, last: null, order: kept.get(own('order'), []) });
  state.views.clear(); state.zooms.clear();
  shown = ''; isNew = true;
  if (desk) desk.load();
  files.clear(); git.clear(); ports.clear();
  $('pair').hidden = true; $('app').hidden = false;
  show(); start();
}
$('machine').onclick = () => { showMenu(false); turn(null); };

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
    if (on != null) { state.over = on; if (state.side !== 'tabs') kept.set('docked', on); }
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
  $('side').classList.toggle('waits', state.tabs.some(t => t.state === 'blocked' && t.id !== pane.id));
}
$('side').onclick = () => showList($('app').classList.contains('away'));
$('shade').onclick = () => showList(false);
upright.addEventListener('change', () => { state.over = false; showList(); });
// At once in the new width, not after the wait below.
$('list').addEventListener('transitionend', e => { if (e.target === $('list') && pane.id && pane.grid) pane.place(); });
const tuck = () => { if (!page.docked()) showList(false); };

// From the left edge to the right: back, on a tablet the list. iOS does so itself in Safari, and then ends the touch;
// not in a page opened from the home screen.
let edge = null;
$('view').addEventListener('touchstart', e => { const t = e.touches[0]; edge = e.touches.length === 1 && t.clientX < 24 && (!wide.matches || $('app').classList.contains('away')) ? t : null; }, { passive: true });
$('view').addEventListener('touchcancel', () => { edge = null; });
$('view').addEventListener('touchend', e => { const t = e.changedTouches[0], from = edge; edge = null; if (from && t.clientX - from.clientX > 70 && Math.abs(t.clientY - from.clientY) < 60) wide.matches ? showList(true) : goBack(); });

function part() {
  clearInterval(pinger); answered();
  const s = ws; ws = null; state.online = false; s?.close();
  lose();
}
// Closed or loaded again: this page does not come back.
addEventListener('pagehide', e => { for (const d of opened()) d.flush(); if (!e.persisted) { say({ t: 'bye' }); peer = ''; } });
document.addEventListener('visibilitychange', () => {
  clearTimeout(away);
  // iOS cuts the line soon after anyway. A window that is covered goes on for a while; for the
  // whole night it would keep the Mac awake.
  if (document.hidden) for (const d of opened()) d.flush();
  if (document.hidden) { if (computer || ports.waits) away = setTimeout(part, computer ? 300000 : 30000); else part(); return; }
  tries = 0;
  show(); connect();
  // Out of date, as far as anybody knows.
  setTimeout(() => { if (!state.online) for (const p of panes()) p.stage.classList.toggle('old', !!p.id); }, 400);
});
addEventListener('online', () => { tries = 0; connect(); });

// MARK: What is shown

// Some colours have others by day (§23.12): as the device has it.
const day = matchMedia('(prefers-color-scheme: light)'), lit = c => (day.matches && c?.light ? c.light : c);
function paintAll() {
  if (!state.looks) return;
  paintPage(lit(state.looks));
  // For the next time (early.js).
  const its = c => ({ dark: c.dark, bar: bar(c), ui: { ...c.ui, ...(computer && { bg: c.terminal.background }) } }), { light } = state.looks;
  kept.set('looks', { ...its(state.looks), ...(light && { light: its(light) }) });
  state.colors = lit(state.looks).terminal;
  for (const p of panes()) if (p.own) { if (p.own.light) p.screen.setColors(lit(p.own)); } else p.screen.setColors(state.colors);
}
day.addEventListener('change', () => { paintAll(); shown = ''; show(); });
const bar = c => (computer ? c.ui.chrome : c.ui.panel);
function paintPage(c) {
  const s = document.documentElement.style, ui = c.ui;
  for (const k in ui) s.setProperty('--' + k, ui[k]);
  // Each terminal of a computer has its own; what is beside them goes with the page.
  if (computer) s.setProperty('--bg', c.terminal.background);
  document.querySelector('meta[name=theme-color]').content = bar(c);
  s.colorScheme = c.dark ? 'dark' : 'light';
}

function show() {
  // On a computer a tab keeps its place in the list, and says there that it waits.
  const tabs = sorted(), waiting = tabs.filter(t => !desk && t.state === 'blocked'), others = tabs.filter(t => !waiting.includes(t)), here = others.filter(t => t.loose && !state.server), macs = others.filter(t => !here.includes(t));
  showMachine(); showLatency();
  const parts = [];
  const group = (title, l) => { if (l.length) { const g = el('div', l.length > 1 ? 'group' : 'group one'); g.append(el('h3', '', title), ...l.map((t, i) => row(t, i === l.length - 1))); parts.push(g); } };
  group(W.waiting, waiting);
  group(W.here, here);
  group(here.length ? W.macs : waiting.length ? W.others : W.all, macs);
  if (!state.tabs.length && state.mac) parts.push(el('h3', '', W.noTabs(state.mac)));
  // Those with terminals of their own, this one, and the others. Seen from there it has none.
  const l = there || !state.mac ? [] : [...machines, state.mark && { ...state.mark, name: state.mac, hub: true }, ...state.hosts].filter(Boolean);
  if (!there && state.mac) parts.push(el('h3', '', W.hosts), ...l.map(h => host(h)), adding());
  const sign = JSON.stringify([tabs, l, l.map(h => isOn.get(h.id)), pane.id, state.held, W === words.zh]);
  // Not under a finger: the row that is held or pulled would be gone.
  if (sign !== shown && !press) { shown = sign; const y = $('tabs').scrollTop; $('tabs').replaceChildren(...parts); $('tabs').scrollTop = y; }
  const t = tab(), f = front();
  if (t) { $('title').textContent = t.title; if (!t.once) state.last = t.id; }
  $('app').classList.toggle('filed', !!stack.length);
  showList();
  typing.look(t, state.online);
  offer(t);
  if (desk) { document.title = (f ?? t)?.title ?? 'carTerm'; return; }
  $('bar').style.visibility = pane.id ? '' : 'hidden';
  if (!pane.id && !pane.none.textContent) pane.none.textContent = W.pick;
}
let shown = '';

// Which one this is, whether the service is on it, and what there is to say when it does not answer.
function showMachine() {
  const { mac, mark } = state, lost = state.lost && !(desk && state.tabs.length), s = mark && sign(mark);
  if (s && lost) Object.assign(s.style, { fill: 'none', stroke: 'var(--warn)', strokeWidth: 1.3 });
  $('machine').disabled = !there; $('machine').ariaLabel = there ? W.toHub(kept.get('mac', '')) : '';
  $('mark').replaceChildren(...(s ? [s] : [])); $('mac').textContent = mac || 'carTerm';
  $('gear').hidden = !!there || !mac;
  $('hub').textContent = W.hub; $('hub').hidden = !!there || state.lost || !mac;
  $('app').classList.toggle('lost', lost); $('lost').hidden = !lost;
  if (!lost) return;
  const seen = kept.get(own('seen'), 0), [h, text, again, last, hint, instead] = $('lost').children;
  h.textContent = W.cannot(mac || 'carTerm'); text.textContent = there ? W.itsOff : W.hubOff; again.textContent = W.retry;
  last.textContent = seen ? W.last(when(seen, W)) : ''; hint.textContent = W.tailscale;
  // Its own page is not needed for that: this one is still here.
  const m = !there && machines.find(m => isOn.get(m.id));
  instead.hidden = !m;
  if (m) { instead.textContent = W.instead(m.name); instead.onclick = () => turn(m); }
}
$('lost').children[2].onclick = e => {
  const b = e.currentTarget;
  b.disabled = true; setTimeout(() => { b.disabled = false; }, 1200);
  tries = 4; clearTimeout(retry); around();
  state.tabs.length ? connect() : start();
};

function showLatency() {
  const now = state.latency != null ? ' · ' + W.ms(state.latency) : '';
  $('count').replaceChildren(state.lost ? warning(W.lost) : state.online || !state.mac ? now.slice(3) : warning(W.reconnecting));
  if (desk) {
    const said = front()?.status;
    return desk.status.replaceChildren(!state.online ? warning(state.lost ? W.lost : W.reconnecting) : said ? el('span', 'now', said + (said === W.unsaved ? ` · ${apple ? '⌘' : 'Ctrl+'}S` : '')) : (machines.length ? state.mac : '') + (machines.length ? now : now.slice(3)));
  }
  const t = tab();
  if (!t) return;
  $('place').replaceChildren(...(state.online ? [t.broken ? warning(t.broken) : t.place, (t.readOnly ? ' · ' + W.readOnly : '') + now] : [warning(W.reconnecting)]));
}
const warning = s => el('b', '', s);

const shapes = {
  circle: ['circle', { cx: 6, cy: 6, r: 4.8 }], square: ['rect', { x: 1.6, y: 1.6, width: 8.8, height: 8.8, rx: 1.2 }],
  diamond: ['path', { d: 'M6 .6 11.4 6 6 11.4 .6 6z' }], triangle: ['path', { d: 'M6 1 11.4 10.6H.6z' }],
};
function sign(t) {
  if (t.file) return shapesOf.file();
  if (!t.shape) { const s = svg('0 0 15 12', '', ['rect', { x: 2.4, y: 1, width: 10.2, height: 7.4, rx: 1.2 }], ['path', { d: 'M.6 10.6h13.8' }]); s.style.width = '15px'; s.style.strokeWidth = 1.2; return s; }
  const s = svg('0 0 12 12', '', shapes[t.shape]);
  s.style.width = '12px'; s.style.fill = day.matches && t.light || t.color; s.style.stroke = 'none';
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
  const b = el('div', 'tab' + (last ? ' last' : '') + (t.id === pane.id ? ' current' : '') + (t.id === state.held ? ' held' : '')), go = el('button', 'go'), grip = el('span', 'grip');
  b.dataset.id = t.id;
  grip.append(svg('0 0 16 12', '', ['path', { d: 'M1 1.5h14M1 6h14M1 10.5h14' }]));
  const mark = el('span', 'sign'); mark.append(sign(t));
  const what = el('div', 'what'), sub = el('div', 'sub'), side = el('div', 'side');
  if (t.state === 'blocked') sub.append(warning(t.words + (t.detail ? W.colon : '')), t.detail ?? '');
  else sub.textContent = t.broken ? `${t.place} · ${t.broken}` : t.words && t.state !== 'working' ? `${t.place} · ${t.words}` : t.place;
  what.append(el('div', 'name', t.title), sub);
  if (desk && t.state === 'blocked') side.append(t.words ?? '');
  if (t.progress >= 0) side.append(t.progress + '%');
  if (t.readOnly) side.append(W.readOnly);
  side.append(...signs(t));
  if (desk) b.title = [t.title, t.place, t.broken ?? t.words].filter(Boolean).join('\n');
  const inside = el('div', 'in'); inside.append(what, side);
  go.append(mark, inside);
  b.append(grip, go);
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
const list = $('tabs');
list.addEventListener('pointerdown', e => {
  const r = e.target.closest('.tab');
  dull = false;
  if (!e.isPrimary || e.button || press?.pulls) return;
  clearTimeout(press?.wait);
  press = { x: e.clientX, y: e.clientY };
  if (!r?.dataset.id && !r?.dataset.host) return;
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
  if (!r?.dataset.id && !r?.dataset.host) return;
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
        state.order = order; kept.set(own('order'), order);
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
  inside.append(el('div', 'name', W.sheet.addMachine));
  b.append(mark, inside);
  b.onclick = () => setup.machine('');
  return b;
}
// A tap opens a tab there; one with terminals of its own is looked at itself.
function host(h) {
  const off = h.url && isOn.get(h.id) === false;
  const b = el('button', 'tab host' + (off ? ' off' : '') + (h.name === state.held ? ' held' : '')), mark = el('span', 'sign'), inside = el('div', 'in');
  mark.append(sign(h));
  inside.append(el('div', 'name', h.name), el('div', 'side', off ? W.off : h.hub ? W.hub : h.readOnly ? W.readOnly : ''));
  b.append(mark, inside);
  // What it is can still be looked at: held, or with the right button.
  b.disabled = off; b.ariaDisabled = off || !!h.readOnly;
  if (!h.url) b.dataset.host = h.name;
  if (desk && h.detail) b.title = h.detail;
  b.onclick = () => { if (!h.readOnly) h.url ? turn(h) : say({ t: 'new', ...(h.hub ? {} : { host: h.name }), ...room() }); };
  return b;
}
$('gear').onclick = () => setup.settings();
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
  const shut = item(W.close, () => close(t));
  shut.classList.add('bad');
  return [l, [shut]];
}

// Of a tab in the list, by its row.
function options(r) {
  const h = r.dataset.host;
  shown = '';
  if (h) {
    showMenu(false);
    state.held = h; r.classList.add('held');
    return dropMenu([...(r.ariaDisabled === 'true' ? [] : [item(h === state.mac ? W.add : W.sheet.connect, () => r.click())]), item(W.sheet.settingsOf, () => setup.machine(h))], r, r.querySelector('.in').getBoundingClientRect().left - 14, true);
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
  m.replaceChildren(...first, ...looks(t, pane), ...last);
}
// How its terminal looks; the size of the text is that of all of them.
function looks(t, p) {
  const out = [], folded = p.folds, all = () => { for (const p of panes()) if (p.grid) p.place(); };
  const set = v => { if (p.single) state.views.set(t.id, v); else { state.view = v; kept.set('view', v); } all(); };
  if (!t.loose) out.push(el('h3', '', W.width), item(W.fold, () => set('fold'), folded), item(W.likeMac, () => set('mac'), !folded));
  if (folded || desk) out.push(sizes());
  if (desk) out.push(item(W.numbers, () => { state.numbers = !state.numbers; kept.set('numbers', state.numbers); all(); panes().forEach(p => p.id && p.tell()); }, state.numbers));
  return out;
}

function sizes() {
  const all = () => { for (const p of panes()) if (p.grid) p.place(); for (const d of opened()) d.scale(); };
  const r = el('div', 'size'), step = d => { state.size = Math.max(8, Math.min(28, state.size + d)); kept.set('size', state.size); n.textContent = state.size; all(); clearTimeout(resizing); resizing = setTimeout(() => panes().forEach(p => p.id && p.tell()), 350); };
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
async function close(t) {
  if (t.busy && await ask({ title: W.closing(t.title), text: W.ends, ok: W.closeIt, bad: true }) === null) return;
  shut = t.id;
  say({ t: 'shut', tab: t.id });
}

// What was written, '' without a field; null: cancelled.
// act: in the tap itself, for what a browser allows only then.
function ask({ title, text, value, hint, ok, bad, act }) {
  const d = $('ask'), field = d.querySelector('input'), [no, yes] = d.querySelectorAll('.two button');
  d.className = '';
  d.querySelector('h3').textContent = title;
  d.querySelector('p').textContent = text ?? '';
  field.hidden = value == null; field.value = value ?? ''; field.placeholder = hint ?? '';
  no.textContent = W.cancel; yes.textContent = ok; yes.className = bad ? 'bad' : '';
  no.onclick = () => d.close('');
  yes.onclick = act ?? null;
  d.returnValue = '';
  d.showModal();
  if (value != null) { field.focus(); field.select(); }
  return new Promise(done => { d.onclose = () => done(d.returnValue === 'yes' ? field.value : null); });
}
// One of several, by its number; null: none of them. A choice: its words, or [words, 'bad'].
function pick({ title, text, choices, cancel }) {
  const d = $('ask');
  d.className = 'several';
  d.querySelector('h3').textContent = title; d.querySelector('p').textContent = text ?? ''; d.querySelector('input').hidden = true;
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
  const { to, path } = place(a.href), d = e.target.closest('.doc') && front(), act = () => ports.visit((d ? d.host : tab()?.host) ?? null, to, path);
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
const closed = host => !!state.hosts.find(h => h.name === host)?.readOnly;
const trouble = (why, host) => (W.why[why === 'connect' && closed(host) ? (state.server ? 'shut' : 'closed') : why] ?? (() => why))(host, state.mac);
Object.assign(page, {
  ask: question, wide, trouble, closed, item, sizes, ahead: front, choose: pick,
  last: () => state.tabs.find(t => t.id === state.last) ?? null,
  open: openFile, view: (d, name, src) => { viewer.open(W.loadingPicture); viewer.show(src ?? name, W.noPicture, !!src); },
  connect: host => { if (host) say({ t: 'new', host, ...room() }); },
  side: () => showList($('app').classList.contains('away')), leave: leaveFile,
  copy: async s => { try { await navigator.clipboard.writeText(s); toast(W.copied, 1200); } catch { /* not allowed */ } },
  // Of a file: something about it is another now; it is not one that is shown as a page.
  changed: () => { if (desk) desk.draw(); showLatency(); files.look(); },
  done: d => { if (desk) desk.remove(desk.of(d.id), d.id); else leaveFile(d); },
  // instead: what turned out to be a folder.
  folder: (host, path, instead) => { if (desk || wide.matches) { if (instead) page.done(instead); } else if (stack.length || history.state?.tab) history.go(-stack.length - (history.state?.tab ? 1 : 0)); setSide('files'); showList(true); files.go(host, path); },
});
const git = new Git({
  ...page, menu: dropMenu, toast, sure: ask, shown: () => (desk ? desk.now.on : pane.id),
  // One command about a repository, in a tab that goes with it; seen(id): it is there.
  // On a phone and a tablet it also goes when another is shown.
  opens: (host, git, seen) => { asked = { at: performance.now(), ends: seen ? null : git.args.slice(0, 2), act: id => seen?.(id) }; say({ t: 'new', host: host ?? undefined, git, ...room() }); },
}, $('git'));
const ports = new Ports({ ...page, toast, sure: ask, near: () => atHome && !there, has: () => !key && !there && !navigator.standalone }, $('ports'));
const files = git.files = ports.files = new Files({ ...page, menu: dropMenu, moved: () => { git.look(); ports.look(); } }, $('files')), ofDocs = { ...page, menu: dropMenu, list: page.folder };
function docOf(p, reply) { const d = new Doc(ofDocs, p, reply); if (desk) docs.set(d.id, d); return d; }

// over: the file with a link to this one; it is there again afterwards.
function openFile(p, over, reply) {
  if (!reply && isPicture(p.path)) return look(p);
  const id = idOf(p.host, p.path);
  if (desk) {
    const had = docs.get(id);
    if (!had) docOf(p, reply);
    desk.file(id);
    had?.go(p.line);
    return front()?.focus();
  }
  if (stack.at(-1)?.id === id) return stack.at(-1).go(p.line);
  if (!over) while (stack.length) stack.pop().end();
  const d = docOf(p, reply);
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
async function look(p, r) {
  viewer.open(W.loadingPicture);
  r ??= await question({ t: 'file', host: p.host ?? undefined, path: p.path });
  if (!$('picture').open) return;
  if (r.name) viewer.show(r.name, W.noPicture); else viewer.failed(r.why ? trouble(r.why, p.host) : W.noPicture);
}
// A place in a terminal, or what stands in a conversation: the Mac knows which file that is.
// shown: a small picture of it is shown large already.
async function follow(a, at, shown) {
  const picture = shown || isPicture((a.file.said ?? a.textContent).replace(/:\d.*$/, '')), late = picture ? 0 : setTimeout(() => toast(W.opening), 300);
  if (picture && !shown) viewer.open(W.loadingPicture);
  const r = await question({ t: 'file', tab: pane.id, at });
  if (late) { clearTimeout(late); toast(''); }
  if (picture) { if ($('picture').open) r.name ? viewer.show(r.name, W.noPicture) : viewer.failed(W.noPicture); return; }
  if (r.why) return toast(trouble(r.why === 'missing' ? 'lost' : r.why, r.host), 2500);
  if (r.kind === 'folder') return page.folder(r.host ?? null, r.path);
  openFile({ host: r.host ?? null, path: r.path, line: r.line }, null, r);
}
// MARK: Settings (§23.12)

const setup = new Sheet({
  ask: question, wide, toast, words: () => W, zh: () => W === words.zh, sure: async q => await ask(q) !== null,
  signOf: name => { const h = name === state.mac ? state.mark : state.hosts.find(h => h.name === name); return h ? sign(h) : null; },
  server: () => state.server, name: () => state.mac, open: page.connect, when: at => when(at, W),
  four: () => { const t = lit(state.looks).terminal; return [t.background, t.text, t.ansi[2], t.ansi[4]]; },
  lang: () => kept.get('lang', ''), speak: l => { kept.set('lang', l); speak(itsLang); label(); shown = ''; show(); },
  updating: on => { renewing = on; }, renewed: renew, stopped: name => { part(); clearTimeout(retry); ended(W.sheet.stopped, W.sheet.stoppedText(name)); },
}, $('setup'));
$('setup').classList.toggle('small', computer);
// A password was asked for at its login: once, whether that is to go on.
function offer(t) {
  const box = $('offer'), h = !there && t && !t.over && t.key, no = kept.get('passwords', []);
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
    const r = await question({ t: 'set', what: 'login', value: t.id });
    yes.disabled = false;
    if (!r.why) never();
    toast(r.why ? setup.why(r.why) : W.sheet.nowKey(h), 3500);
    show(); keyboard.take();
  };
}

let toasting = 0;
function toast(s, time) { const t = $('toast'); clearTimeout(toasting); t.textContent = s; t.hidden = !s; if (time) toasting = setTimeout(() => { t.hidden = true; }, time); }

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
  state.lost = true;
  $('app').hidden = false; $('pair').hidden = true;
  show();
}
// There is nothing more to see here.
function ended(title, text) {
  clearTimeout(retry);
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
    const its = await crypto.subtle?.digest('SHA-256', new TextEncoder().encode(mine));
    const a = await fetch('/api/pair', { method: 'POST', body: JSON.stringify({ code, name: deviceName(), own: its && btoa(String.fromCharCode(...new Uint8Array(its))) }) });
    const said = await a.json().catch(() => ({}));
    if (a.ok) { if (said.key) { kept.set('key', key = said.key); comesFrom(); } $('code').blur(); $('pair').hidden = true; connect(); return; }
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
  typing.name(); $('picture').querySelector('button').ariaLabel = W.closeIt; $('add').ariaLabel = W.add; $('gear').ariaLabel = W.sheet.settings; $('direct').ariaLabel = W.terminal; $('side').ariaLabel = W.list; $('again').textContent = W.again;
  $('which').children[0].textContent = W.all; $('which').children[1].textContent = W.files; $('which').children[3].textContent = W.ports.title; git.draw(); ports.draw();
}

async function start() {
  const at = there, s = await session();
  if (at !== there) return;
  if (!s) { offline(); clearTimeout(retry); retry = setTimeout(start, 3000); return; }
  state.lost = false;
  speak(itsLang = s.lang);
  if (!there) from = s.server ?? '';
  label(); setSide(state.side);
  // The width of a cell is that of the font.
  await Promise.all([document.fonts.load('12px Term'), document.fonts.load('700 12px Term')]).catch(() => {});
  // Scanned, or opened from the terminal that shows them: with the digits (§23.12).
  const digits = /^#(\d{6})$/.exec(location.hash)?.[1];
  if (digits) history.replaceState(null, '', '/');
  if (!s.paired) { refused(s); if (digits && !there) { $('code').value = digits; pair(); } return; }
  $('pair').hidden = true;
  connect();
}
addEventListener('pageshow', e => { if (e.persisted) connect(); });
if ('serviceWorker' in navigator) navigator.serviceWorker.register('/sw.js').catch(() => {});
start();
