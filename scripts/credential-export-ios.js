// ============================================================
// CheckinDeck - 凭据配置工具 (iOS / Scriptable)
// 参考 Windows 版 checkindeck.cmd 的菜单流程改造
// ------------------------------------------------------------
// 与 Windows 版的差异（重要）：
//   Windows 版会从本机已登录的桌面客户端「自动解密导出」AT/RT；
//   iOS 是沙箱系统，无法读取其它 App 的数据，设备上也没有
//   WorkBuddy / Qoder / TRAE 桌面端的登录态，因此无法自动导出。
//   本版改为「手动输入凭据 -> 校验 -> 生成 checkindeck 可识别的
//   Secret/JSON -> 复制到剪贴板」，菜单交互与 cmd 一致。
//
// 运行方式：
//   1) App Store 安装 Scriptable（免费）
//   2) 把本文件保存到「文件」App；或在共享表单里
//      「共享 -> Scriptable -> 保存脚本」
//   3) 在 Scriptable 中打开本脚本，点 ▶ 运行
//   4) 选平台 -> 输入凭据 -> 结果自动复制 -> 粘贴到 checkindeck 面板
//
// 仅用于你本人已授权的账号，请勿分享真实凭据。
// ============================================================

const PHONE_RE = /^\+?[0-9]{5,20}$/;
const DEVICE_RE = /^[0-9]{12,20}$/;
// 用字符串构造正则，避免正则字面量里转义 / 的歧义
const TOKEN_RE = new RegExp("^[A-Za-z0-9._~+/=-]+$");

function trim(v) {
  return String(v == null ? "" : v).trim();
}

function checkPhone(phone) {
  if (!PHONE_RE.test(phone)) {
    throw new Error("手机号格式不正确（5-20 位数字，可带 + 前缀）");
  }
}

function checkToken(value, name) {
  if (!value) throw new Error(name + " 不能为空");
  if (/\s/.test(value)) throw new Error(name + " 不能包含空白字符");
  if (!TOKEN_RE.test(value)) throw new Error(name + " 含有非法字符");
}

function checkUid(uid) {
  if (!uid) throw new Error("UID 不能为空");
  if (/\s/.test(uid)) throw new Error("UID 不能包含空白字符");
}

// ---------- 原生交互封装 ----------
async function choose(title, message, options) {
  const a = new Alert();
  a.title = title;
  a.message = message;
  options.forEach(function (t) { a.addAction(t); });
  a.addCancelAction("取消");
  return await a.present(); // 取消返回 -1
}

async function inputFields(title, message, fields) {
  const a = new Alert();
  a.title = title;
  if (message) a.message = message;
  fields.forEach(function (f) { a.addTextField(f); });
  a.addAction("确定");
  a.addCancelAction("取消");
  const result = await a.present();
  if (result === -1) return null;
  return fields.map(function (_, i) { return trim(a.textFieldValue(i)); });
}

async function showError(message) {
  const a = new Alert();
  a.title = "配置失败";
  a.message = String(message || "未知错误");
  a.addAction("知道了");
  await a.present();
}

async function output(title, text, note) {
  console.log("=== " + title + " ===\n" + text + (note ? "\n\n提示: " + note : ""));
  Pasteboard.copyString(text);
  const preview = text.length > 600 ? text.slice(0, 600) + "\n…（完整内容已复制到剪贴板）" : text;
  const a = new Alert();
  a.title = "已生成并复制";
  a.message = (note ? note + "\n\n" : "") + preview;
  a.addAction("完成");
  await a.present();
}

// ---------- 各平台 ----------
async function workbuddy() {
  const purpose = await choose("WorkBuddy", "选择输出用途", ["首次配置 (Secret)", "后续维护 (JSON)"]);
  if (purpose === -1) return;
  const v = await inputFields(
    "WorkBuddy",
    "输入本人 WorkBuddy 账号手机号与从客户端导出的 AT/RT",
    ["手机号", "Access Token (AT)", "Refresh Token (RT)"]
  );
  if (!v) return;
  const phone = v[0], at = v[1], rt = v[2];
  checkPhone(phone);
  checkToken(at, "access_token");
  checkToken(rt, "refresh_token");

  let text, note = "";
  if (purpose === 0) {
    text = phone + ":" + at + ":" + rt;
  } else {
    // 与 Windows cmd 的输出结构一致：refresh_token 在前
    const node = {};
    node[phone] = { refresh_token: rt, access_token: at };
    text = JSON.stringify(node, null, 2);
  }
  if (!at.startsWith("eyJ") || !rt.startsWith("eyJ")) {
    note = "AT/RT 不以 eyJ 开头，请确认是 WorkBuddy 的令牌";
  }
  await output("WorkBuddy " + (purpose === 0 ? "Secret" : "JSON"), text, note);
}

async function qoder() {
  const purpose = await choose("Qoder CN", "选择输出用途", ["首次配置 (Secret)", "后续维护 (JSON)"]);
  if (purpose === -1) return;
  const v = await inputFields(
    "Qoder CN",
    "输入本人 Qoder CN 账号手机号与 AT/RT（AT 以 dt- 开头，RT 以 drt- 开头）",
    ["手机号", "Access Token (dt-)", "Refresh Token (drt-)"]
  );
  if (!v) return;
  const phone = v[0], at = v[1], rt = v[2];
  checkPhone(phone);
  checkToken(at, "access_token");
  checkToken(rt, "refresh_token");

  let text, note = "";
  if (purpose === 0) {
    text = phone + ":" + at + ":" + rt;
  } else {
    const node = {};
    node[phone] = { access_token: at, refresh_token: rt };
    text = JSON.stringify(node, null, 2);
  }
  if (!at.startsWith("dt-") || !rt.startsWith("drt-")) {
    note = "Qoder 的 AT 应以 dt- 开头、RT 应以 drt- 开头，请确认";
  }
  await output("Qoder CN " + (purpose === 0 ? "Secret" : "JSON"), text, note);
}

async function trae() {
  const purpose = await choose("TRAE CN", "选择输出用途", ["首次配置 (Secret)", "后续维护 (JSON)"]);
  if (purpose === -1) return;
  const v = await inputFields(
    "TRAE CN",
    "ReqSource：1=TRAE CN，2=SOLO CN；设备号为 12-20 位数字",
    ["UID", "Access Token (AT)", "Refresh Token (RT)", "Device ID", "ReqSource (1/2)"]
  );
  if (!v) return;
  const uid = v[0], at = v[1], rt = v[2], device = v[3], source = v[4];
  checkUid(uid);
  checkToken(at, "accessToken");
  checkToken(rt, "refreshToken");
  if (!DEVICE_RE.test(device)) throw new Error("deviceId 必须是 12-20 位真实设备号");
  if (source !== "1" && source !== "2") throw new Error("ReqSource 必须为 1（TRAE CN）或 2（SOLO CN）");

  let text, note = "";
  if (purpose === 0) {
    text = [uid, at, rt, device, source].join(":");
  } else {
    const node = [{
      uid: uid,
      accessToken: at,
      refreshToken: rt,
      deviceId: device,
      req_source: Number(source)
    }];
    text = JSON.stringify(node, null, 2);
  }
  if (!at.startsWith("eyJ") || !rt.startsWith("eyJ")) {
    note = "AT/RT 不以 eyJ 开头，请确认是 TRAE 的令牌";
  }
  await output("TRAE CN " + (purpose === 0 ? "Secret" : "JSON"), text, note);
}

async function codearts() {
  const v = await inputFields(
    "Huawei CodeArts",
    "首次配置与后续维护均使用 JSON 数组。请输入本人华为云控制台创建的 AK/SK。",
    ["AK", "SK"]
  );
  if (!v) return;
  const ak = v[0], sk = v[1];
  checkToken(ak, "AK");
  checkToken(sk, "SK");
  if (!/^[\x00-\x7F]+$/.test(ak) || !/^[\x00-\x7F]+$/.test(sk)) {
    throw new Error("AK/SK 只能包含 ASCII 字符");
  }
  const text = JSON.stringify([{ ak: ak, sk: sk }], null, 2);
  await output("Huawei CodeArts JSON", text, "仅粘贴到自己的 checkindeck 私有面板，不要公开");
}

// ---------- 主菜单（与 cmd 一致）----------
async function main() {
  while (true) {
    const choice = await choose(
      "CheckinDeck · 凭据配置 (iOS)",
      "仅用于本人已授权账号，请勿分享真实凭据。\niOS 需手动输入凭据（无法读取桌面客户端登录态）。",
      ["1  WorkBuddy", "2  Qoder CN", "3  TRAE CN", "4  Huawei CodeArts", "0  退出"]
    );
    if (choice === -1 || choice === 4) break;
    try {
      if (choice === 0) await workbuddy();
      else if (choice === 1) await qoder();
      else if (choice === 2) await trae();
      else if (choice === 3) await codearts();
    } catch (e) {
      await showError(e && e.message ? e.message : e);
    }
  }
}

await main();
