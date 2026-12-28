// Runtime protocol recon for the 3.8 client.
// Dumps the JS network/protocol modules and records RPC traffic into
// Saved/Chisa/net_probe_*.txt so the server side can recover message ids.
(function () {
  "use strict";

  var UE;
  var saved = "";
  try { UE = require("ue"); } catch (e) { return; }
  try { saved = UE.KismetSystemLibrary.GetProjectSavedDirectory(); } catch (e) { saved = ""; }

  var staticFile = saved + "Chisa/net_probe_static.txt";
  var trafficFile = saved + "Chisa/net_probe_traffic.txt";

  function save(path, text) {
    try { return !!UE.KuroStaticLibrary.SaveStringToFile(text, path); } catch (e) { return false; }
  }

  var out = [];
  function line(s) { if (out.length < 4000) out.push(s); }

  function typeName(v) {
    try {
      if (v === null) return "null";
      if (v === undefined) return "undefined";
      var t = typeof v;
      if (t !== "object" && t !== "function") return t;
      if (t === "function") return "function " + (v.name || "");
      var c = v.constructor && v.constructor.name;
      return c ? "[" + c + "]" : "[object]";
    } catch (e) { return "?"; }
  }

  function describe(v, depth, path, seen) {
    try {
      if (v === null || v === undefined) return line(path + " = " + String(v));
      var t = typeof v;
      if (t === "number" || t === "string" || t === "boolean" || t === "bigint") {
        var s = String(v);
        if (s.length > 160) s = s.slice(0, 160) + "...";
        return line(path + " = " + s);
      }
      if (t === "function") {
        line(path + " = [function " + (v.name || "") + "/" + v.length + "]");
        try {
          var s = Function.prototype.toString.call(v);
          if (s) line(path + ".src = " + s.replace(/\s+/g, " ").slice(0, 300));
        } catch (es) {}
        if (depth <= 0) return;
        var fkeys = [];
        try { fkeys = Object.getOwnPropertyNames(v); } catch (e) { return; }
        for (var fi = 0; fi < fkeys.length && fi < 60; fi++) {
          var fk = fkeys[fi];
          if (fk === "length" || fk === "name" || fk === "prototype" || fk === "arguments" || fk === "caller") continue;
          var fv;
          try { fv = v[fk]; } catch (e2) { line(path + "." + fk + " = [getter threw]"); continue; }
          describe(fv, depth - 1, path + "." + fk, seen);
        }
        return;
      }
      if (seen.indexOf ? seen.indexOf(v) >= 0 : false) return line(path + " = [circular]");
      seen.push(v);
      line(path + " = " + typeName(v));
      if (depth <= 0) return;
      var keys = [];
      try { keys = Object.getOwnPropertyNames(v); } catch (e3) { return; }
      for (var i = 0; i < keys.length && i < 120; i++) {
        var k = keys[i];
        if (k === "length" || k === "name" || k === "prototype" || k === "arguments" || k === "caller") continue;
        var val;
        try { val = v[k]; } catch (e4) { line(path + "." + k + " = [getter threw]"); continue; }
        describe(val, depth - 1, path + "." + k, seen);
      }
    } catch (e5) {
      try { line(path + " = [describe error]"); } catch (e6) {}
    }
  }

  var DEPTHS = ["", "../", "../../", "../../../", "../../../../", "../../../../../"];
  function reqAny(rel) {
    for (var d = 0; d < DEPTHS.length; d++) {
      var base = DEPTHS[d] + rel;
      var cands = [base, base + ".js"];
      for (var c = 0; c < cands.length; c++) {
        try {
          var m = require(cands[c]);
          if (m !== undefined && m !== null) return { path: cands[c], mod: m };
        } catch (e) {}
      }
    }
    return null;
  }

  var mods = {
    Protocol: reqAny("Core/Define/Net/Protocol") ||
      reqAny("Core/Define/Protocol") || reqAny("Core/Net/Protocol") || reqAny("Game/Common/Protocol"),
    Net: reqAny("Core/Net/Net") || reqAny("Game/Common/Net"),
    NetDefine: reqAny("Core/Define/Net/NetDefine") || reqAny("Core/Define/NetDefine"),
    NetInfo: reqAny("Core/Net/NetInfo"),
    NetHostInfo: reqAny("Core/Net/NetHostInfo"),
    Http: reqAny("Core/Http/Http"),
  };

  function dumpStatic() {
    out = [];
    line("NETPROBE2 " + new Date().toISOString());
    var k;
    for (k in mods) {
      if (!Object.prototype.hasOwnProperty.call(mods, k)) continue;
      var m = mods[k];
      if (m) {
        line("MODULE " + k + " <- " + m.path);
        describe(m.mod, 4, k, []);
      } else {
        line("MODULE " + k + " MISSING");
      }
    }
    try {
      var gk = Object.getOwnPropertyNames(globalThis);
      line("GLOBAL keys(" + gk.length + "): " + gk.slice(0, 400).join(","));
    } catch (e) {}
    try { line("NATIVE ue keys: " + Object.getOwnPropertyNames(UE).slice(0, 300).join(",")); } catch (e) {}
    save(staticFile, out.join("\n"));
  }

  // ---- traffic recording ----
  var tbuf = [];
  function tline(s) { tbuf.push(s); if (tbuf.length > 600) tbuf.splice(0, tbuf.length - 600); }
  function flushTraffic() { try { save(trafficFile, "NETPROBE2\n" + tbuf.join("\n")); } catch (e) {} }

  function argsDesc(args) {
    var parts = [];
    for (var i = 0; i < args.length && i < 6; i++) {
      var a = args[i];
      var t = typeof a;
      try {
        if (t === "number" || t === "bigint") parts.push(String(a));
        else if (t === "string") parts.push(JSON.stringify(a.length > 160 ? a.slice(0, 160) : a));
        else if (t === "boolean" || a === null || a === undefined) parts.push(String(a));
        else if (t === "function") parts.push("[fn]");
        else {
          var ks = Object.keys(a);
          var obj = {};
          for (var j = 0; j < ks.length && j < 24; j++) {
            var v = a[ks[j]];
            if (typeof v === "number" || typeof v === "string" || typeof v === "boolean") obj[ks[j]] = v;
          }
          parts.push(JSON.stringify(obj));
        }
      } catch (e) { parts.push("[arg?]"); }
    }
    return parts.join(" ");
  }

  var hooked = 0;
  function hookFn(obj, key, label) {
    try {
      var orig = obj[key];
      if (typeof orig !== "function") return;
      if (orig.__netprobe) return;
      var wrapped = function () {
        try { tline("[" + label + "] " + key + " " + argsDesc(arguments)); } catch (e) {}
        return orig.apply(this, arguments);
      };
      wrapped.__netprobe = true;
      obj[key] = wrapped;
      hooked++;
    } catch (e) {}
  }

  function hookObject(obj, label, depth, seen) {
    try {
      if (!obj || (typeof obj !== "object" && typeof obj !== "function")) return;
      if (seen.indexOf(obj) >= 0) return;
      seen.push(obj);
      var names = [];
      try { names = Object.getOwnPropertyNames(obj); } catch (e) { return; }
      for (var i = 0; i < names.length && i < 80; i++) {
        var n = names[i];
        if (n === "length" || n === "name" || n === "prototype" || n === "arguments" || n === "caller") continue;
        var v;
        try { v = obj[n]; } catch (e2) { continue; }
        if (typeof v === "function" && /send|rpc|request|msg|recv|receive|dispatch|handle|onmessage|notify/i.test(n)) {
          hookFn(obj, n, label);
        } else if (depth > 0 && v && typeof v === "object") {
          hookObject(v, label + "." + n, depth - 1, seen);
        }
      }
      try {
        var proto = obj.prototype;
        if (proto && typeof proto === "object") {
          var pnames = Object.getOwnPropertyNames(proto);
          for (var p = 0; p < pnames.length && p < 80; p++) {
            var pn = pnames[p];
            if (/send|rpc|request|msg|recv|receive|dispatch|handle|onmessage|notify/i.test(pn)) {
              hookFn(proto, pn, label + ".prototype");
            }
          }
        }
      } catch (e3) {}
    } catch (e4) {}
  }

  function hookAll() {
    var seen = [];
    for (var k in mods) {
      if (!Object.prototype.hasOwnProperty.call(mods, k)) continue;
      if (mods[k] && mods[k].mod) hookObject(mods[k].mod, k, 2, seen);
    }
    // Common singletons also worth watching.
    var extra = ["Game/Manager/ControllerHolder", "Game/GlobalData"];
    for (var i = 0; i < extra.length; i++) {
      var r = reqAny(extra[i]);
      if (r) hookObject(r.mod, extra[i], 1, seen);
    }
    try { tline("[netprobe] hooks=" + hooked + " t=" + new Date().toISOString()); } catch (e) {}
  }

  try { dumpStatic(); } catch (e) {}
  try { hookAll(); } catch (e) {}
  try { setInterval(flushTraffic, 6000); } catch (e) {}
  try { setTimeout(dumpStatic, 9000); } catch (e) {}
  try { setTimeout(function () { flushTraffic(); }, 3000); } catch (e) {}

  try {
    var G = (typeof globalThis !== "undefined") ? globalThis : this;
    if (G) {
      G.__netprobe2 = { dump: dumpStatic, flush: flushTraffic, mods: mods };
    }
  } catch (e) {}
})();
