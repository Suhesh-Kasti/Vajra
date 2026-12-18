console.log('[root] universal root bypass loaded');

var done = {};
var ROOT_PKGS = [
  'com.topjohnwu.magisk', 'io.github.vvb2060.magisk', 'com.noshufou.android.su',
  'com.noshufou.android.su.elite', 'eu.chainfire.supersu', 'com.koushikdutta.superuser',
  'com.thirdparty.superuser', 'com.yellowes.su', 'com.kingroot.kinguser',
  'com.kingo.root', 'com.smedialink.oneclickroot', 'com.zhiqupk.root.global',
  'com.alephzain.framaroot', 'de.robv.android.xposed', 'de.robv.android.xposed.installer',
  'com.saurik.substrate', 'com.devadvance.rootcloak', 'com.formyhm.hideroot',
  'com.amphoras.hidemyroot', 'com.amphoras.hidemyrootadfree', 'com.zachspong.temprootremovejb',
  'com.ramdroid.appquarantine', 'com.ramdroid.appquarantinepro', 'com.oasisfeng.island',
  'org.lsposed.manager', 'com.frida', 're.frida.server'
];
var ROOT_PATHS = [
  '/system/app/Superuser.apk', '/sbin/su', '/system/bin/su', '/system/xbin/su',
  '/data/local/xbin/su', '/data/local/bin/su', '/system/sd/xbin/su',
  '/system/bin/failsafe/su', '/data/local/su', '/su/bin/su', '/magisk/.core/bin/su',
  '/sbin/.magisk', '/data/adb/magisk', '/data/adb/modules', '/system/xbin/daemonsu',
  '/system/etc/init.d/99SuperSUDaemon', '/system/xbin/busybox', '/system/bin/busybox',
  '/data/local/tmp/frida-server', '/data/local/tmp/re.frida.server', '/sdcard/frida'
];

function stack() {
  try {
    var Log = Java.use('android.util.Log');
    var T = Java.use('java.lang.Throwable');
    return Log.getStackTraceString(T.$new());
  } catch (e) { return ''; }
}
function suspicious(text) {
  return /\b(su|magisk|superuser|daemonsu|busybox|frida|xposed|substrate)\b/i.test(text || '');
}

function hookRootBeer() {
  if (done.rb) return;
  try {
    var RB = Java.use('com.scottyab.rootbeer.RootBeer');
    var ms = RB.class.getDeclaredMethods();
    var n = 0;
    ms.forEach(function (m) {
      var name = m.getName(), ret = m.getReturnType().getName();
      if (ret === 'boolean' && /root|detect|check|su|busy|danger|test/i.test(name)) {
        try {
          RB[name].overloads.forEach(function (o) {
            o.implementation = function () { console.log('[root] RootBeer.' + name + ' -> false'); return false; };
          });
          n++;
        } catch (e) {}
      }
    });
    try {
      RB.checkForBinary.overloads.forEach(function (o) {
        o.implementation = function (s) { console.log('[root] RootBeer.checkForBinary(' + s + ') -> false'); return false; };
      });
    } catch (e) {}
    done.rb = true;
    console.log('[root] RootBeer hooked (' + n + ')');
  } catch (e) {}
  try {
    var RBN = Java.use('com.scottyab.rootbeer.RootBeerNative');
    RBN.checkForRoot.overloads.forEach(function (o) {
      o.implementation = function () { console.log('[root] RootBeerNative -> 0'); return 0; };
    });
    done.rbn = true;
  } catch (e) {}
}

function hookFiles() {
  if (done.files) return;
  try {
    var File = Java.use('java.io.File');
    ['exists', 'isFile', 'canRead', 'canExecute'].forEach(function (m) {
      try {
        File[m].overload().implementation = function () {
          var p = '';
          try { p = '' + this.getAbsolutePath(); } catch (e) {}
          if (ROOT_PKGS.length && ROOT_PATHS.some(function (x) { return p === x || p.indexOf(x) === 0; })) {
            console.log('[root] File.' + m + '(' + p + ') -> false');
            return false;
          }
          return this[m]();
        };
      } catch (e) {}
    });
    done.files = true;
    console.log('[root] File hooks installed');
  } catch (e) {}
}

function hookExec() {
  if (done.exec) return;
  try {
    var Runtime = Java.use('java.lang.Runtime');
    var echo = ['/system/bin/echo', ''];
    Runtime.exec.overload('java.lang.String').implementation = function (cmd) {
      if (suspicious(cmd)) { console.log('[root] exec blocked: ' + cmd); return this.exec(echo); }
      return this.exec(cmd);
    };
    Runtime.exec.overload('[Ljava.lang.String;').implementation = function (cmd) {
      var s = cmd ? cmd.join(' ') : '';
      if (suspicious(s)) { console.log('[root] exec blocked: ' + s); return this.exec(echo); }
      return this.exec(cmd);
    };
    try {
      Runtime.exec.overload('java.lang.String', '[Ljava.lang.String;').implementation = function (cmd, env) {
        if (suspicious(cmd)) { console.log('[root] exec blocked: ' + cmd); return this.exec(echo); }
        return this.exec(cmd, env);
      };
    } catch (e) {}
    done.exec = true;
    console.log('[root] Runtime.exec hooks installed');
  } catch (e) {}
  try {
    var PB = Java.use('java.lang.ProcessBuilder');
    PB.start.overload().implementation = function () {
      var s = '';
      try { s = this.command().toString(); } catch (e) {}
      if (suspicious(s)) {
        console.log('[root] ProcessBuilder blocked: ' + s);
        try {
          this.command().clear();
          this.command().add('/system/bin/echo');
        } catch (e) {}
      }
      return this.start();
    };
    done.pb = true;
  } catch (e) {}
}

function hookBuild() {
  if (done.build) return;
  try {
    var Build = Java.use('android.os.Build');
    function set(field, value) {
      try { Build[field].value = value; console.log('[root] Build.' + field + ' = ' + value); } catch (e) {}
    }
    set('TAGS', 'release-keys');
    set('TYPE', 'user');
    try {
      var fp = Build.FINGERPRINT.value;
      if (fp) set('FINGERPRINT', fp.replace('test-keys', 'release-keys'));
    } catch (e) {}
    set('SERIAL', 'unknown');
    done.build = true;
  } catch (e) {}
}

function hookSELinux() {
  if (done.se) return;
  try {
    var S = Java.use('android.os.SELinux');
    S.isSELinuxEnforced.overload().implementation = function () { return true; };
    try {
      S.isSELinuxPolicyDisabled.overload().implementation = function () { return false; };
    } catch (e) {}
    done.se = true;
    console.log('[root] SELinux hooks installed');
  } catch (e) {}
}

function hookPackageManager() {
  if (done.pm) return;
  try {
    var PM = Java.use('android.app.ApplicationPackageManager');
    var NNF = Java.use('android.content.pm.PackageManager$NameNotFoundException');
    try {
      PM.getPackageInfo.overload('java.lang.String', 'int').implementation = function (name, flags) {
        if (ROOT_PKGS.indexOf(name) >= 0) {
          console.log('[root] hide package ' + name);
          throw NNF.$new(name);
        }
        return this.getPackageInfo(name, flags);
      };
    } catch (e) {}
    try {
      PM.getInstalledPackages.overload('int').implementation = function (flags) {
        var list = this.getInstalledPackages(flags);
        try {
          for (var i = list.size() - 1; i >= 0; i--) {
            var p = list.get(i);
            if (ROOT_PKGS.indexOf(p.packageName.value) >= 0) list.remove(i);
          }
        } catch (e) {}
        return list;
      };
      PM.getInstalledApplications.overload('int').implementation = function (flags) {
        var list = this.getInstalledApplications(flags);
        try {
          for (var i = list.size() - 1; i >= 0; i--) {
            var p = list.get(i);
            if (ROOT_PKGS.indexOf(p.packageName.value) >= 0) list.remove(i);
          }
        } catch (e) {}
        return list;
      };
    } catch (e) {}
    done.pm = true;
    console.log('[root] PackageManager hooks installed');
  } catch (e) {}
}


function hookOtherRootLibraries() {
  if (done.otherlibs) return;
  try {
    var SU = Java.use('eu.chainfire.libsuperuser.Shell$SU');
    SU.available.overload().implementation = function () { console.log('[root] LibSU.available -> false'); return false; };
    done.otherlibs = true;
  } catch (e) {}
  try {
    var RT = Java.use('com.stericson.RootTools.RootTools');
    ['isRootAvailable', 'isAccessGiven', 'isBusyboxAvailable'].forEach(function (m) {
      try { RT[m].overload().implementation = function () { console.log('[root] RootTools.' + m + ' -> false'); return false; }; } catch (e) {}
    });
    done.otherlibs = true;
  } catch (e) {}
  try {
    var LS = Java.use('com.topjohnwu.superuser.Shell');
    if (LS.isRoot) {
      LS.isRoot.overload().implementation = function () { console.log('[root] LibSU.isRoot -> false'); return false; };
    }
    done.otherlibs = true;
  } catch (e) {}
}

function hookSystemProperties() {
  if (done.sysprop) return;
  try {
    var SP = Java.use('android.os.SystemProperties');
    var safe = {
      'ro.debuggable': '0', 'ro.secure': '1', 'ro.build.tags': 'release-keys',
      'ro.build.type': 'user', 'service.adb.root': '0', 'ro.kernel.qemu': '0'
    };
    SP.get.overload('java.lang.String').implementation = function (k) {
      if (safe[k] !== undefined) { console.log('[root] SystemProperties ' + k + ' -> ' + safe[k]); return safe[k]; }
      return this.get(k);
    };
    try {
      SP.get.overload('java.lang.String', 'java.lang.String').implementation = function (k, d) {
        if (safe[k] !== undefined) return safe[k];
        return this.get(k, d);
      };
    } catch (e) {}
    done.sysprop = true;
    console.log('[root] SystemProperties hooks installed');
  } catch (e) {}
}

function hookDebug() {
  if (done.dbg) return;
  try {
    var D = Java.use('android.os.Debug');
    D.isDebuggerConnected.overload().implementation = function () { return false; };
    try { D.waitingForDebugger.overload().implementation = function () { return false; }; } catch (e) {}
    done.dbg = true;
    console.log('[root] debugger hooks installed');
  } catch (e) {}
}

function hookExit() {
  if (done.exit) return;
  try {
    var Sys = Java.use('java.lang.System');
    Sys.exit.overload('int').implementation = function (code) {
      var st = stack();
      if (/root|jail|magisk|tamper|security|integrity/i.test(st)) {
        console.log('[root] System.exit(' + code + ') blocked\n' + st);
        return;
      }
      return this.exit(code);
    };
    var Rt = Java.use('java.lang.Runtime');
    Rt.exit.overload('int').implementation = function (code) {
      var st = stack();
      if (/root|jail|magisk|tamper|security|integrity/i.test(st)) {
        console.log('[root] Runtime.exit(' + code + ') blocked\n' + st);
        return;
      }
      return this.exit(code);
    };
    var Proc = Java.use('android.os.Process');
    Proc.killProcess.overload('int').implementation = function (pid) {
      var st = stack();
      if (/root|jail|magisk|tamper|security|integrity/i.test(st)) {
        console.log('[root] killProcess blocked\n' + st);
        return;
      }
      return this.killProcess(pid);
    };
    done.exit = true;
    console.log('[root] exit hooks installed');
  } catch (e) {}
  try {
    var A = Java.use('android.app.Activity');
    A.finishAndRemoveTask.overload().implementation = function () {
      console.log('[root] finishAndRemoveTask blocked\n' + stack());
    };
  } catch (e) {}
}

var flutterHooked = {};
var lastFlutterScan = 0;
function hookFlutterHandlers() {
  var now = Date.now();
  if (now - lastFlutterScan < 1500) return;
  lastFlutterScan = now;
  var classes = Java.enumerateLoadedClassesSync();
  var count = 0;
  classes.forEach(function (name) {
    if (!/^[A-Za-z0-9_.$]+$/.test(name) || flutterHooked[name]) return;
    try {
      var C = Java.use(name);
      if (!C.onMethodCall) return;
      C.onMethodCall.overloads.forEach(function (o) {
        o.implementation = function (call, result) {
          var m = '';
          try { m = '' + call.method.value; } catch (e) {}
          if (/jail|root/i.test(m)) {
            console.log('[root] ' + name + '.onMethodCall(' + m + ') -> false');
            try { result.success(false); } catch (e) {}
            return;
          }
          return o.call(this, call, result);
        };
        count++;
      });
      flutterHooked[name] = true;
    } catch (e) {}
  });
  if (count) console.log('[root] hooked ' + count + ' MethodCallHandler overload(s)');
}

function scan() {
  Java.perform(function () {
    hookRootBeer();
    hookFiles();
    hookExec();
    hookBuild();
    hookSELinux();
    hookOtherRootLibraries();
    hookSystemProperties();
    hookDebug();
    hookPackageManager();
    hookExit();
    hookFlutterHandlers();
  });
}

try {
  var CL = Java.use('java.lang.ClassLoader');
  CL.loadClass.overload('java.lang.String').implementation = function (name) {
    var c = this.loadClass(name);
    if (/root|jail|magisk|tamper|security|integrity|frida/i.test(name)) {
      setTimeout(scan, 0);
    }
    return c;
  };
} catch (e) {}

scan();
var tries = 0;
var iv = setInterval(function () {
  tries++;
  scan();
  if (tries > 20) { clearInterval(iv); console.log('[root] scan finished'); }
}, 1000);
