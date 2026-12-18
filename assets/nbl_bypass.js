console.log('[nbl] script loaded');

var done = { rb: false, rbn: false, plugin: false, probe: false, exit: false, finish: false, p8: false };

function tryRootBeer() {
  if (done.rb) return;
  try {
    var RB = Java.use('com.scottyab.rootbeer.RootBeer');
    var ms = RB.class.getDeclaredMethods();
    var n = 0;
    ms.forEach(function (m) {
      var name = m.getName();
      var ret = m.getReturnType().getName();
      if (ret === 'boolean' && /root|detect|check|su|busy|danger|test/i.test(name)) {
        try {
          RB[name].overloads.forEach(function (o) {
            o.implementation = function () {
              console.log('[nbl] RootBeer.' + name + ' -> false');
              return false;
            };
          });
          n++;
        } catch (e) {}
      }
    });
    try {
      RB.checkForBinary.overloads.forEach(function (o) {
        o.implementation = function (s) {
          console.log('[nbl] RootBeer.checkForBinary(' + s + ') -> false');
          return false;
        };
      });
    } catch (e) {}
    done.rb = true;
    console.log('[nbl] RootBeer hooked (' + n + ' methods)');
  } catch (e) {}
}

function tryRootBeerNative() {
  if (done.rbn) return;
  try {
    var RBN = Java.use('com.scottyab.rootbeer.RootBeerNative');
    RBN.checkForRoot.overloads.forEach(function (o) {
      o.implementation = function () {
        console.log('[nbl] RootBeerNative.checkForRoot -> 0');
        return 0;
      };
    });
    done.rbn = true;
    console.log('[nbl] RootBeerNative hooked');
  } catch (e) {}
}

function tryPlugin() {
  if (done.plugin) return;
  var names = [
    'appmire.be.flutterjailbreakdetection.FlutterJailbreakDetectionPlugin',
    'appmire.be.flutterjailbreakdetection.FlutterJailbreakDetection',
    'be.appmire.flutterjailbreakdetection.FlutterJailbreakDetectionPlugin'
  ];
  for (var i = 0; i < names.length; i++) {
    try {
      var P = Java.use(names[i]);
      var ms = P.class.getDeclaredMethods();
      ms.forEach(function (m) {
        var name = m.getName();
        var ret = m.getReturnType().getName();
        console.log('[nbl] plugin ' + ret + ' ' + name);
        if (ret === 'boolean') {
          try {
            P[name].overloads.forEach(function (o) {
              o.implementation = function () {
                console.log('[nbl] plugin.' + name + ' -> false');
                return false;
              };
            });
          } catch (e) {}
        }
      });
      done.plugin = true;
      console.log('[nbl] jailbreak plugin hooked: ' + names[i]);
      return;
    } catch (e) {}
  }
}

function tryP8() {
  if (done.p8) return;
  try {
    var P = Java.use('P8.a');
    var ms = P.class.getDeclaredMethods();
    ms.forEach(function (m) {
      console.log('[nbl] P8.a method: ' + m.getReturnType().getName() + ' ' + m.getName());
    });
    P.onMethodCall.overloads.forEach(function (o) {
      o.implementation = function (call, result) {
        var method = '';
        try { method = '' + call.method.value; } catch (e) {}
        console.log('[nbl] P8.a onMethodCall: [' + method + ']');
        // The jailbreak plugin closes the activity in onMethodCall when it
        // believes the device is rooted. Answer "not rooted" and never let
        // the original implementation run.
        try { result.success(false); } catch (e) {}
        console.log('[nbl] P8.a result -> false');
      };
    });
    done.p8 = true;
    console.log('[nbl] P8.a hooked');
  } catch (e) {}
}

var NBL_LEAF = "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";
var NBL_INTER = "MIIEjTCCA3WgAwIBAgIQDQd4KhM/xvmlcpbhMf/ReTANBgkqhkiG9w0BAQsFADBhMQswCQYDVQQGEwJVUzEVMBMGA1UEChMMRGlnaUNlcnQgSW5jMRkwFwYDVQQLExB3d3cuZGlnaWNlcnQuY29tMSAwHgYDVQQDExdEaWdpQ2VydCBHbG9iYWwgUm9vdCBHMjAeFw0xNzExMDIxMjIzMzdaFw0yNzExMDIxMjIzMzdaMGAxCzAJBgNVBAYTAlVTMRUwEwYDVQQKEwxEaWdpQ2VydCBJbmMxGTAXBgNVBAsTEHd3dy5kaWdpY2VydC5jb20xHzAdBgNVBAMTFkdlb1RydXN0IFRMUyBSU0EgQ0EgRzEwggEiMA0GCSqGSIb3DQEBAQUAA4IBDwAwggEKAoIBAQC+F+jsvikKy/65LWEx/TMkCDIuWegh1Ngwvm4QyISgP7oU5d79eoySG3vOhC3w/3jEMuipoH1fBtp7m0tTpsYbAhch4XA7rfuD6whUgajeErLVxoiWMPkC/DnUvbgi74BJmdBiuGHQSd7LwsuXpTEGG9fYXcbTVN5SATYqDfbexbYxTMwVJWoVb6lrBEgM3gBBqiiAiy800xu1Nq07JdCIQkBsNpFtZbIZhsDSfzlGWP4wEmBQ3O67c+ZXkFr2DcrXBEtHam80Gp2SNhou2U5U7UesDL/xgLK6/0d76TnEVMSUVJkZ8VeZr+IUIlvoLrtjLbqugb0T3OYXW+CQU0kBAgMBAAGjggFAMIIBPDAdBgNVHQ4EFgQUlE/UXYvkpOKmgP792PkA76O+AlcwHwYDVR0jBBgwFoAUTiJUIBiV5uNu5g/6+rkS7QYXjzkwDgYDVR0PAQH/BAQDAgGGMB0GA1UdJQQWMBQGCCsGAQUFBwMBBggrBgEFBQcDAjASBgNVHRMBAf8ECDAGAQH/AgEAMDQGCCsGAQUFBwEBBCgwJjAkBggrBgEFBQcwAYYYaHR0cDovL29jc3AuZGlnaWNlcnQuY29tMEIGA1UdHwQ7MDkwN6A1oDOGMWh0dHA6Ly9jcmwzLmRpZ2ljZXJ0LmNvbS9EaWdpQ2VydEdsb2JhbFJvb3RHMi5jcmwwPQYDVR0gBDYwNDAyBgRVHSAAMCowKAYIKwYBBQUHAgEWHGh0dHBzOi8vd3d3LmRpZ2ljZXJ0LmNvbS9DUFMwDQYJKoZIhvcNAQELBQADggEBAIIcBDqC6cWpyGUSXAjjAcYwsK4iiGF7KweG97i1RJz1kwZhRoo6orU1JtBYnjzBc4+/sXmnHJk3mlPyL1xuIAt9sMeC7+vreRIF5wFBC0MCN5sbHwhNN1JzKbifNeP5ozpZdQFmkCo+neBiKR6HqIA+LMTMCMMuv2khGGuPHmtDze4GmEGZtYLyF8EQpa5YjPuV6k2Cr/N3XxFpT3hRpt/3usU/Zb9wfKPtWpoznZ4/44c1p9rzFcZYrWkj3A+7TNBJE0GmP2fhXhP1D/XVfIW/h0yCJGEiV9Glm/uGOa3DXHlmbAcxSyCRraG+ZBkA7h4SeM6Y8l/7MBRpPCz6l8Y=";
var BURP_CA = "MIID1zCCAr+gAwIBAgIFAOx6wI0wDQYJKoZIhvcNAQELBQAwgYoxFDASBgNVBAYTC1BvcnRTd2lnZ2VyMRQwEgYDVQQIEwtQb3J0U3dpZ2dlcjEUMBIGA1UEBxMLUG9ydFN3aWdnZXIxFDASBgNVBAoTC1BvcnRTd2lnZ2VyMRcwFQYDVQQLEw5Qb3J0U3dpZ2dlciBDQTEXMBUGA1UEAxMOUG9ydFN3aWdnZXIgQ0EwHhcNMTQwNzExMjMwODMxWhcNMzYwNzExMjMwODMxWjCBijEUMBIGA1UEBhMLUG9ydFN3aWdnZXIxFDASBgNVBAgTC1BvcnRTd2lnZ2VyMRQwEgYDVQQHEwtQb3J0U3dpZ2dlcjEUMBIGA1UEChMLUG9ydFN3aWdnZXIxFzAVBgNVBAsTDlBvcnRTd2lnZ2VyIENBMRcwFQYDVQQDEw5Qb3J0U3dpZ2dlciBDQTCCASIwDQYJKoZIhvcNAQEBBQADggEPADCCAQoCggEBANwMXKVNCd9RxrhiReWxzeU2F5hEzIvk1nAr701eHHaqrDwyVO0/W9U8I65ZjZv4Qbn9QCauld6Ry9n5azqaUfaduOy/eR0XWq9yN+gqV4BZrWFxIaeAfj6aaQdaN0m4tG5V6CqvRYDE7hNx5LVSv6PKKA7BbHFr0P671Da/JqSoBnrbPZ+aJ/3vLdYtqq5tmPnFXP39TCaSm1saODWaiIwENTpTqtGlrNZ//x76lxE0dsevFyhD6QbOzF8XlCmaqVRyyF+ILsLjlG2m4B+qU+9hdBsJ7Kl59+5GVJ/0/CWPKYy1R+jV6SgOCTEST8T5limi6oLrExOF/35EAMCP76ECAwEAAaNCMEAwDwYDVR0TAQH/BAUwAwEB/zAdBgNVHQ4EFgQUdeYM4rWJodDdEvjVeOjaNUOoLskwDgYDVR0PAQH/BAQDAgGGMA0GCSqGSIb3DQEBCwUAA4IBAQA/G1JEKZUwgm6tCIx7gaM2ACdbiS+SywHrd3HyHq4l8Vg/DRRrA7mrjBfe4ph12B3jez/LREGkNNgHAdpA2+PRJmRAIUDl3j65BGBDzek+tR2nmqLTK/ljEXDawE6eJuEmh27/EN6VQAiOWESn59jPuJWAP7gLULII/NkBdLxyDgN/n7MNX8rATB6E/FCypGdmNEFsL88/YyFTB4cwQ8WJgkIUYzup7auFYNAPym3l9PX9OkiKSXVKT9tfh6zcuXD3y02H7Zp9q+84JzY7sKvCNZDXaDc7ZPJdEH+kMXOBVTT9RLyNbKCzBYQMjgUjLoRy3qnf6aPMwFqoAZi9Eu1B";

function tryProbe() {
  if (done.probe) return;
  try {
    var CP = Java.use('dev.hieucg.http_security_pinning.CertificateProbe');
    var Base64 = Java.use('android.util.Base64');
    var ArrayList = Java.use('java.util.ArrayList');
    CP.fetch.overloads.forEach(function (o) {
      o.implementation = function (req) {
        var host = '?';
        try { host = '' + req.host.value; } catch (e) {}
        if (/nepalbank\.com\.np/i.test(host)) {
          console.log('[nbl] pin probe ' + host + ' -> real chain + Burp CA');
          var list = ArrayList.$new();
          list.add(Base64.decode(NBL_LEAF, 0));
          list.add(Base64.decode(NBL_INTER, 0));
          list.add(Base64.decode(BURP_CA, 0));
          return list;
        }
        console.log('[nbl] pin probe ' + host + ' -> original');
        var r = o.call(this, req);
        try {
          console.log('[nbl] pin probe returned ' + r.size() + ' certs');
        } catch (e) {}
        return r;
      };
    });
    done.probe = true;
    console.log('[nbl] CertificateProbe.fetch hooked');
  } catch (e) {}
}

function stackTrace() {
  try {
    var Log = Java.use('android.util.Log');
    var Throwable = Java.use('java.lang.Throwable');
    return Log.getStackTraceString(Throwable.$new());
  } catch (e) {
    return '(no stack: ' + e + ')';
  }
}

function tryExit() {
  if (done.exit) return;
  try {
    var Sys = Java.use('java.lang.System');
    Sys.exit.overload('int').implementation = function (code) {
      console.log('[nbl] System.exit(' + code + ') blocked\n' + stackTrace());
    };
    var Rt = Java.use('java.lang.Runtime');
    Rt.exit.overload('int').implementation = function (code) {
      console.log('[nbl] Runtime.exit(' + code + ') blocked\n' + stackTrace());
    };
    var Proc = Java.use('android.os.Process');
    Proc.killProcess.overload('int').implementation = function (pid) {
      console.log('[nbl] Process.killProcess(' + pid + ') blocked\n' + stackTrace());
    };
    done.exit = true;
    console.log('[nbl] exit hooks installed');
  } catch (e) {}
}

function tryFinish() {
  if (done.finish) return;
  try {
    var Activity = Java.use('android.app.Activity');
    Activity.finish.overloads.forEach(function (o) {
      o.implementation = function () {
        console.log('[nbl] Activity.finish() called\n' + stackTrace());
        return o.call(this);
      };
    });
    try {
      Activity.finishAndRemoveTask.overload().implementation = function () {
        console.log('[nbl] Activity.finishAndRemoveTask() blocked\n' + stackTrace());
      };
    } catch (e) {}
    done.finish = true;
    console.log('[nbl] Activity.finish logger installed');
  } catch (e) {}
}

function scan() {
  Java.perform(function () {
    tryRootBeer();
    tryRootBeerNative();
    tryPlugin();
    tryP8();
    tryProbe();
    tryExit();
    tryFinish();
  });
}

// Trigger as soon as the app loads the relevant classes.
try {
  var CL = Java.use('java.lang.ClassLoader');
  CL.loadClass.overload('java.lang.String').implementation = function (name) {
    var c = this.loadClass(name);
    if (/RootBeer|Jailbreak|http_security_pinning|CertificateProbe/i.test(name)) {
      console.log('[nbl] class loaded: ' + name);
      setTimeout(scan, 0);
    }
    return c;
  };
} catch (e) {
  console.log('[nbl] ClassLoader hook failed: ' + e);
}

scan();
var tries = 0;
var iv = setInterval(function () {
  tries++;
  scan();
  if (tries > 40) {
    clearInterval(iv);
    console.log('[nbl] scan finished');
  }
}, 500);
