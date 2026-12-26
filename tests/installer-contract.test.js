const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path').win32;
const vm = require('node:vm');
const test = require('node:test');

const sdk = 'C:\\candidate-sdk';
const include = sdk + '\\include';
const lib = sdk + '\\lib';
const source = fs.readFileSync(require('node:path').join(__dirname, '../src/installer.js'), 'utf8');
const detectorSource = fs.readFileSync(require('node:path').join(__dirname, '../src/detector.js'), 'utf8');
const uiSource = fs.readFileSync(require('node:path').join(__dirname, '../src/ui.js'), 'utf8');

function fixture() {
  const files = new Map(), folders = new Set(), writes = [], alerts = [], failingDeletes = new Set(), texts = new Map();
  const norm = p => path.normalize(p).toLowerCase();
  function folder(p) {
    const n = norm(p);
    if (folders.has(n)) return;
    folders.add(n);
    if (path.dirname(n) !== n) folder(path.dirname(n));
  }
  function file(p, size = 1) {
    folder(path.dirname(p));
    files.set(norm(p), size);
  }
  [include + '\\ege.h', include + '\\graphics.h', include + '\\ege\\types.h',
    ...['stdint.h', 'egecontrolbase.h', 'button.h', 'label.h', 'sys_edit.h', 'fps.h', 'camera_capture.h'].map(h => include + '\\ege\\' + h),
    lib + '\\mingw64\\libgraphics.a', lib + '\\codeblocks\\libgraphics.a',
    lib + '\\redpanda\\libgraphics.a', lib + '\\clion\\libgraphics.a',
    lib + '\\msvc\\x86\\graphics.lib', lib + '\\msvc\\x86\\graphicsd.lib',
    lib + '\\msvc\\x64\\graphics.lib', lib + '\\msvc\\x64\\graphicsd.lib'
  ].forEach(p => file(p));

  function textFile(p, contents) { file(p, contents.length); texts.set(norm(p), contents); }
  textFile(sdk + '\\version.txt', '26.12.0');
  textFile(lib + '\\mingw64\\compiler-version.txt', '16.2.0\r\n');
  textFile(lib + '\\mingw64\\compiler-target.txt', 'x86_64-w64-mingw32\r\n');
  const templates = 'C:\\app\\assets\\templates\\codeblocks';
  for (const name of ['EGE_Project.template', 'EGE_Project.cbp', 'main.cpp']) file(templates + '\\' + name);

  const fso = {
    FolderExists: p => folders.has(norm(p)),
    FileExists: p => files.has(norm(p)),
    GetFile: p => ({ Size: files.get(norm(p)) }),
    OpenTextFile: p => {
      if (!texts.has(norm(p)) || !files.has(norm(p))) throw Error('missing text');
      return { ReadAll: () => texts.get(norm(p)), Close() {} };
    },
    GetFolder: p => ({ Files: [...files.keys()].filter(f => path.dirname(f) === norm(p)).map(Path => ({ Path })), SubFolders: [...folders].filter(f => path.dirname(f) === norm(p) && f !== norm(p)).map(Path => ({ Path })) }),
    GetFileName: p => path.basename(p),
    GetParentFolderName: p => path.dirname(p),
    CreateFolder: p => { writes.push(['mkdir', norm(p)]); folder(p); },
    CopyFile: (src, dest) => { writes.push(['file', norm(src), norm(dest)]); file(dest, files.get(norm(src))); },
    CopyFolder: (src, dest) => { writes.push(['folder', norm(src), norm(dest)]); folder(dest); },
    DeleteFolder: p => writes.push(['deleteFolder', norm(p)]),
    DeleteFile: p => { if (failingDeletes.has(norm(p))) throw Error('simulated locked file'); writes.push(['deleteFile', norm(p)]); files.delete(norm(p)); }
  };
  function Enumerator(items) {
    let i = 0;
    this.atEnd = () => i >= items.length;
    this.moveNext = () => { i++; };
    this.item = () => items[i];
  }
  const context = vm.createContext({
    ActiveXObject: function(name) {
      if (name === 'Scripting.FileSystemObject') return fso;
      if (name !== 'ADODB.Stream') return {};
      let bytes = [], index = 0;
      return { Open() {}, Close() {}, LoadFromFile(p) { bytes = Array(files.get(norm(p))).fill(42); index = 0; },
        get EOS() { return index === bytes.length; }, Read(n) { const value = bytes.slice(index, index+n); index += value.length; return value; } };
    },
    VBArray: function(bytes) { this.toArray = () => bytes; },
    Enumerator,
    location: { pathname: '/C:/app/installer/setup.hta' },
    window: { log() {} },
    document: { getElementById: () => ({}) },
    alert: text => alerts.push(text),
    libsPath: sdk
  });
  vm.runInContext(source, context);
  function env(type, name, root = 'C:\\compiler') {
    folder(root + '\\include');
    folder(root + '\\lib');
    if (type === 'mingw') {
      const target = /mingw32/i.test(name) ? 'i686-w64-mingw32' : 'x86_64-w64-mingw32';
      file(root + '\\lib\\gcc\\' + target + '\\16.2.0\\libgcc.a');
    }
    return { type, name, path: root, found: true, msvcVersion: type === 'vs' ? '14.44.34920' : undefined, includePath: root + '\\include', libPath: root + '\\lib' };
  }
  function install(ide) {
    let result;
    context.Installer.install([ide], () => {}, (success, message) => { result = { success, message }; }, sdk);
    return result;
  }
  function uninstall(ide) {
    let result;
    context.Installer.uninstall([ide], () => {}, (success, message) => { result = { success, message }; }, sdk);
    return result;
  }
  return { context, files, folders, writes, alerts, norm, folder, file, textFile, templates, env, install, uninstall, failingDeletes, remove: p => files.delete(norm(p)) };
}

test('flat MinGW-w64 payload installs library and headers to the right directory', () => {
  const f = fixture();
  const ide = f.env('mingw', 'MinGW-w64');
  assert.equal(f.context.Installer.getInstallIssue(ide, sdk), '');
  assert.equal(f.install(ide).success, true);
  assert.ok(f.writes.some(w => w[0] === 'file' && w[1] === f.norm(lib + '\\mingw64\\libgraphics.a') && w[2] === f.norm(ide.libPath + '\\libgraphics.a')));
  assert.ok(!f.writes.some(w => w.some(p => String(p).includes('mingw64\\x64'))));
});

test('legacy Dev-C++ and MinGW32, unsupported VS and 32-bit Red Panda make no writes', () => {
  const f = fixture();
  const cases = [
    f.env('devcpp', 'Dev-C++'), f.env('mingw', 'MSYS2 MinGW32'),
    { ...f.env('vs-legacy', 'Visual Studio 2015'), supported: false },
    f.env('redpanda', 'Red Panda C++', 'C:\\RedPanda\\MinGW32')
  ];
  for (const ide of cases) {
    assert.notEqual(f.context.Installer.getInstallIssue(ide, sdk), '');
    assert.equal(f.install(ide).success, false);
  }
  assert.deepEqual(f.writes, []);
});

test('missing or empty library and required header fail before copying any headers', () => {
  for (const missing of [lib + '\\mingw64\\libgraphics.a', include + '\\ege.h', include + '\\graphics.h', include + '\\ege\\types.h']) {
    const f = fixture();
    const ide = f.env('mingw', 'MinGW-w64');
    f.remove(missing);
    assert.equal(f.install(ide).success, false, missing);
    assert.deepEqual(f.writes, [], missing);
  }
  const f = fixture();
  f.file(lib + '\\mingw64\\libgraphics.a', 0);
  assert.equal(f.install(f.env('mingw', 'MinGW-w64')).success, false);
  assert.deepEqual(f.writes, []);
});

test('missing destination directory prevents partial writes', () => {
  const f = fixture();
  const ide = f.env('mingw', 'MinGW-w64');
  f.folders.delete(f.norm(ide.libPath));
  assert.equal(f.install(ide).success, false);
  assert.deepEqual(f.writes, []);
});

test('MSVC Release and Debug libraries are installed into separate architectures', () => {
  const f = fixture();
  const ide = { ...f.env('vs', 'Visual Studio 2026'), msvcPath: 'C:\\compiler' };
  f.folder(ide.libPath + '\\x86');
  f.folder(ide.libPath + '\\amd64');
  assert.equal(f.context.Installer.getInstallIssue(ide, sdk), '');
  assert.equal(f.install(ide).success, true);
  for (const filename of ['graphics.lib', 'graphicsd.lib']) {
    assert.ok(f.writes.some(w => w[0] === 'file' && w[1] === f.norm(lib + '\\msvc\\x86\\' + filename) && w[2] === f.norm(ide.libPath + '\\x86\\' + filename)));
    assert.ok(f.writes.some(w => w[0] === 'file' && w[1] === f.norm(lib + '\\msvc\\x64\\' + filename) && w[2] === f.norm(ide.libPath + '\\amd64\\' + filename)));
  }
});

test('MSVC missing one architecture or debug lib cannot overwrite headers or install only half', () => {
  const f = fixture();
  const ide = { ...f.env('vs', 'Visual Studio 2026'), msvcPath: 'C:\\compiler' };
  f.folder(ide.libPath + '\\x86');
  assert.equal(f.install(ide).success, false);
  assert.deepEqual(f.writes, []);
  f.folder(ide.libPath + '\\x64');
  f.remove(lib + '\\msvc\\x64\\graphicsd.lib');
  assert.equal(f.install(ide).success, false);
  assert.deepEqual(f.writes, []);
});

test('CodeBlocks with no bundled compiler remains template-only; missing supported payload blocks full install', () => {
  const f = fixture();
  const templateOnly = { type: 'codeblocks', name: 'CodeBlocks', path: 'C:\\cb', found: true, includePath: '', libPath: '' };
  assert.equal(f.context.Installer.getInstallIssue(templateOnly, sdk), '');
  const ide = f.env('codeblocks', 'CodeBlocks');
  f.remove(lib + '\\codeblocks\\libgraphics.a');
  assert.equal(f.install(ide).success, false);
  assert.deepEqual(f.writes, []);
});

test('UI disables unavailable install and rechecks on programmatic activation', () => {
  const f = fixture();
  // Deliberately omit Detector to avoid triggering real HTA discovery.
  vm.runInContext(uiSource, f.context);
  const ide = f.env('devcpp', 'Dev-C++');
  const html = f.context.renderIDEItem(ide, 0, true);
  assert.match(html, /btn-install[^>]*disabled/);
  assert.match(html, /不再提供 Dev-C\+\+ 专用库/);
  f.context.detectedIDEs = [ide];
  f.context.doInstall(0, true);
  assert.equal(f.alerts.length, 1);
  assert.deepEqual(f.writes, []);
  const supported = f.env('mingw', 'MinGW-w64');
  assert.doesNotMatch(f.context.renderIDEItem(supported, 0, true), /btn-install[^>]*disabled/);
});

test('unsupported legacy and builtin/template IDE uninstall refuses both UI and direct calls', () => {
  const f = fixture();
  vm.runInContext(uiSource, f.context);
  for (const [type,name] of [['devcpp','Dev-C++'],['mingw','MinGW32'],['vs-legacy','VS 2015'],['redpanda','Red Panda'],['clion','CLion'],['codeblocks','Code::Blocks']]) {
    const ide = {...f.env(type,name), egeInstalled:true};
    f.file(ide.includePath + '\\ege.h');
    assert.notEqual(f.context.Installer.getUninstallIssue(ide,sdk),'');
    const html = f.context.renderIDEItem(ide,0,true);
    assert.match(html,/btn-uninstall[^>]*disabled/);
    f.context.detectedIDEs = [ide];
    f.context.doUninstall(0,true);
    assert.equal(f.uninstall(ide).success,false);
    assert.ok(f.files.has(f.norm(ide.includePath + '\\ege.h')));
  }
  assert.deepEqual(f.writes,[]);
});

test('current-version uninstall removes only matching files, including both MSVC architectures', () => {
  const f = fixture();
  const ide = {...f.env('vs','Visual Studio 2026'), msvcPath:'C:\\compiler'};
  for (const h of ['ege.h','graphics.h','ege\\types.h']) f.file(ide.includePath+'\\'+h);
  f.file(ide.includePath+'\\ege\\custom-user.h',3);
  f.file(ide.libPath+'\\graphics.lib',5); // unrelated root library
  for (const dir of ['x86','amd64']) for (const name of ['graphics.lib','graphicsd.lib']) f.file(ide.libPath+'\\'+dir+'\\'+name);
  assert.equal(f.uninstall(ide).success,true);
  for (const dir of ['x86','amd64']) for (const name of ['graphics.lib','graphicsd.lib']) assert.ok(!f.files.has(f.norm(ide.libPath+'\\'+dir+'\\'+name)));
  assert.ok(f.files.has(f.norm(ide.includePath+'\\ege\\custom-user.h')));
  assert.ok(f.files.has(f.norm(ide.libPath+'\\graphics.lib')));
  assert.ok(!f.writes.some(w=>w[0]==='deleteFolder'));
});

test('mismatched version refuses entire uninstall before deleting anything', () => {
  const f=fixture(), ide=f.env('mingw','MinGW-w64');
  f.file(ide.includePath+'\\ege.h');
  f.file(ide.libPath+'\\libgraphics.a',9);
  assert.equal(f.uninstall(ide).success,false);
  assert.deepEqual(f.writes,[]);
});

test('partial delete failure restores previously removed file', () => {
  const f=fixture(), ide=f.env('mingw','MinGW-w64');
  f.file(ide.includePath+'\\ege.h');
  f.file(ide.libPath+'\\libgraphics.a');
  f.failingDeletes.add(f.norm(ide.libPath+'\\libgraphics.a'));
  assert.equal(f.uninstall(ide).success,false);
  assert.ok(f.files.has(f.norm(ide.includePath+'\\ege.h')));
  assert.ok(f.files.has(f.norm(ide.libPath+'\\libgraphics.a')));
  assert.ok(f.writes.some(w=>w[0]==='file'&&w[2]===f.norm(ide.includePath+'\\ege.h')));
});

test('exact linker floor enforced independently of VS instance or supported flag', () => {
  const f=fixture();
  vm.runInContext(detectorSource,f.context);
  const variants = [
    ['14.16.27023',false], ['14.28.29915',false], ['14.29.30132',false],
    ['14.29.30133',true],['14.29.30159',true],['14.30.30705',true],['14.50.35717',true],['',false],['unknown',false]
  ];
  for (const [version,allowed] of variants) {
    const ide={...f.env('vs','Visual Studio 2026'), msvcPath:'C:\\compiler', msvcVersion:version, supported:true};
    f.folder(ide.libPath+'\\x86'); f.folder(ide.libPath+'\\x64');
    assert.equal(f.context.Detector.isMsvcVersionSupported(version),allowed,version);
    assert.equal(f.context.Installer.getInstallIssue(ide,sdk)==='',allowed,version);
    assert.equal(f.context.Installer.getUninstallIssue(ide,sdk)==='',allowed,version);
    if (!allowed) {
      assert.equal(f.install(ide).success,false);
      assert.equal(f.uninstall(ide).success,false);
    }
  }
  assert.deepEqual(f.writes,[]);
});

test('dedicated x64 GCC variant path, architecture and compiler version are checked before writes', () => {
  for (const [type,ver] of [['redpanda','11.4.0'],['clion','13.1.0'],['codeblocks','14.2.0']]) {
    const f=fixture(), ide=f.env(type,type);
    const target=ide.libPath+'\\gcc\\x86_64-w64-mingw32\\'+ver;
    assert.notEqual(f.context.Installer.getInstallIssue(ide,sdk),'');
    f.folder(ide.libPath+'\\gcc\\i686-w64-mingw32\\'+ver);
    assert.notEqual(f.context.Installer.getInstallIssue(ide,sdk),'');
    f.folder(target);
    assert.equal(f.context.Installer.getInstallIssue(ide,sdk),'');
    if(type!=='codeblocks') {
      assert.equal(f.install(ide).success,true);
      assert.ok(f.writes.some(w=>w[0]==='file' && w[1]===f.norm(lib+'\\'+type+'\\libgraphics.a')));
    }
    f.writes.length=0;
    f.folder(ide.libPath+'\\gcc\\x86_64-w64-mingw32\\99.0.0');
    assert.equal(f.install(ide).success,false);
    assert.deepEqual(f.writes,[]);
  }
});
test('CodeBlocks template and wizard declare complete Windows native libraries; GNU-only 64-bit compiler', () => {
  const root=require('node:path').join(__dirname,'../assets/templates/codeblocks');
  const cbp=fs.readFileSync(root+'/EGE_Project.cbp','utf8');
  const wizard=fs.readFileSync(root+'/wizard/wizard.script','utf8');
  for(const name of ['graphics','gdiplus','gdi32','imm32','msimg32','ole32','oleaut32','winmm','uuid','mf','mfplat','mfreadwrite','mfuuid','shlwapi','propsys']) {
    assert.ok(cbp.includes('library="'+name+'"'),name);
    assert.ok(wizard.includes('AddLinkLib(_T("'+name+'"))'),name);
  }
  assert.match(cbp,/option="-m64"/);
  assert.match(wizard,/AddCompilerPage\(_T\("gcc"\)/);
});

test('generic MinGW validates actual GCC target and matching SDK version instead of a label', () => {
  const valid = fixture();
  const ide = valid.env('mingw', 'Custom GCC with no bitness in label');
  assert.equal(valid.context.Installer.getInstallIssue(ide,sdk), '');
  assert.equal(valid.install(ide).success,true);
  for (const reason of ['i686-only','mixed-target','wrong-version','missing-runtime','missing-profile']) {
    const f = fixture(), target = f.env('mingw','MinGW-w64');
    const base = target.libPath + '\\gcc';
    const x64 = base + '\\x86_64-w64-mingw32';
    const v = x64 + '\\16.2.0';
    if(reason === 'i686-only') {
      f.folders.delete(f.norm(x64));
      f.file(base+'\\i686-w64-mingw32\\16.2.0\\libgcc.a');
    }
    if(reason === 'mixed-target') f.file(base+'\\i686-w64-mingw32\\16.2.0\\libgcc.a');
    if(reason === 'wrong-version') {
      f.folders.delete(f.norm(v));
      f.file(x64+'\\17.0.0\\libgcc.a');
    }
    if(reason === 'missing-runtime') f.remove(v+'\\libgcc.a');
    if(reason === 'missing-profile') {
      f.remove(lib+'\\mingw64\\compiler-version.txt');
      f.remove(lib+'\\mingw64\\compiler-target.txt');
    }
    assert.notEqual(f.context.Installer.getInstallIssue(target,sdk),'', reason);
    assert.equal(f.install(target).success,false,reason);
    assert.equal(f.uninstall(target).success,false,reason);
    assert.deepEqual(f.writes,[],reason);
  }
});

test('missing/empty CodeBlocks template assets block writes for template-only and compiler installs', () => {
  for (const missing of ['EGE_Project.template','EGE_Project.cbp','main.cpp']) {
    for (const empty of [false,true]) {
      const f=fixture(), ide=f.env('codeblocks','CodeBlocks');
      f.folder(ide.libPath+'\\gcc\\x86_64-w64-mingw32\\14.2.0');
      if(empty) f.file(f.templates+'\\'+missing,0);
      else f.remove(f.templates+'\\'+missing);
      const templateOnly={type:'codeblocks',name:'CodeBlocks',path:'C:\\cb',found:true,includePath:'',libPath:''};
      for(const target of [ide,templateOnly]) {
        assert.match(f.context.Installer.getInstallIssue(target,sdk),/模板/);
        assert.equal(f.install(target).success,false);
      }
      assert.deepEqual(f.writes,[]);
    }
  }
});
