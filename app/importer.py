"""凭据导入解析与校验（支持面板粘贴导入与手动填写）."""
from __future__ import annotations

import json
import re

PHONE_RE = re.compile(r"^\+?[0-9]{5,20}$")
DEVICE_RE = re.compile(r"^[0-9]{12,20}$")
TOKEN_RE = re.compile(r"^[A-Za-z0-9._~+/=-]+$")


def _text_lines(text: str) -> list[str]:
    text = (text or "").replace("\ufeff", "").replace("\u00a0", " ")
    return [ln.strip() for ln in re.split(r"\r?\n", text) if ln.strip()]


def _try_json(text: str):
    try:
        return json.loads(text)
    except (ValueError, TypeError):
        return None


def _require_str(value, name: str) -> str:
    if not isinstance(value, str) or not value.strip():
        raise ValueError(f"{name} 不能为空")
    v = value.strip()
    if any(ch.isspace() for ch in v):
        raise ValueError(f"{name} 不能包含空白字符")
    return v


# ---------------------------------------------------------------- WorkBuddy
def _norm_workbuddy(acc: dict, warnings: list[str]) -> dict:
    phone = _require_str(acc.get("phone"), "手机号")
    if not PHONE_RE.fullmatch(phone):
        raise ValueError("手机号格式不正确（应为 5-20 位数字，可带 +）")
    at = _require_str(acc.get("access_token"), "access_token")
    rt = _require_str(acc.get("refresh_token"), "refresh_token")
    for name, val in (("access_token", at), ("refresh_token", rt)):
        if not TOKEN_RE.fullmatch(val):
            raise ValueError(f"{name} 含有非法字符")
    out = {"phone": phone, "access_token": at, "refresh_token": rt}
    if isinstance(acc.get("updated"), str) and acc["updated"].strip():
        out["updated"] = acc["updated"].strip()
    if not at.startswith("eyJ") or not rt.startswith("eyJ"):
        warnings.append(f"{phone}: Token 不以 eyJ 开头，请确认是 WorkBuddy 的 AT/RT")
    return out


def _parse_phone_tokens(text: str, kind: str) -> tuple[list[dict], list[str]]:
    warnings: list[str] = []
    data = _try_json(text)
    accounts: list[dict] = []
    if isinstance(data, dict):
        rows = data.get("accounts") if isinstance(data.get("accounts"), list) else None
        if rows is not None:
            for i, item in enumerate(rows, 1):
                if not isinstance(item, dict):
                    raise ValueError(f"第 {i} 个账号格式错误")
                accounts.append(item)
        elif any(k in data for k in ("access_token", "refresh_token", "phone")):
            accounts.append(data)
        else:  # {手机号: {access_token, refresh_token}}
            for phone, ent in data.items():
                if not isinstance(ent, dict):
                    raise ValueError("JSON 账号格式错误")
                accounts.append({"phone": phone, **ent})
    elif isinstance(data, list):
        for i, item in enumerate(data, 1):
            if not isinstance(item, dict):
                raise ValueError(f"第 {i} 个账号格式错误")
            accounts.append(item)
    else:
        for idx, line in enumerate(_text_lines(text), 1):
            parts = [p.strip() for p in line.split(":")]
            if len(parts) != 3:
                raise ValueError(f"第 {idx} 行格式错误，应为「手机号:AT:RT」")
            accounts.append({"phone": parts[0], "access_token": parts[1], "refresh_token": parts[2]})

    if not accounts:
        raise ValueError("没有解析到任何账号")

    normalizer = _norm_workbuddy if kind == "workbuddy" else _norm_qoder
    out: list[dict] = []
    seen: set[str] = set()
    for item in accounts:
        acc = normalizer(item, warnings)
        if acc["phone"] in seen:
            raise ValueError(f"手机号重复：{acc['phone']}")
        seen.add(acc["phone"])
        out.append(acc)
    return out, warnings


def parse_workbuddy(text: str) -> tuple[list[dict], list[str]]:
    return _parse_phone_tokens(text, "workbuddy")


# ------------------------------------------------------------------- Qoder
def _norm_qoder(acc: dict, warnings: list[str]) -> dict:
    phone = _require_str(acc.get("phone"), "手机号")
    if not PHONE_RE.fullmatch(phone):
        raise ValueError("手机号格式不正确（应为 5-20 位数字，可带 +）")
    at = _require_str(acc.get("access_token"), "access_token")
    rt = _require_str(acc.get("refresh_token"), "refresh_token")
    for name, val in (("access_token", at), ("refresh_token", rt)):
        if not TOKEN_RE.fullmatch(val):
            raise ValueError(f"{name} 含有非法字符")
    out = {"phone": phone, "access_token": at, "refresh_token": rt}
    if isinstance(acc.get("expires"), (int, float)) and not isinstance(acc.get("expires"), bool):
        out["expires"] = int(acc["expires"])
    if not at.startswith("dt-") or not rt.startswith("drt-"):
        warnings.append(f"{phone}: Qoder 的 AT 应以 dt- 开头、RT 应以 drt- 开头，请确认")
    return out


def parse_qoder(text: str) -> tuple[list[dict], list[str]]:
    return _parse_phone_tokens(text, "qoder")


# -------------------------------------------------------------------- TRAE
def _norm_trae(acc: dict, warnings: list[str]) -> dict:
    uid = _require_str(acc.get("uid") or acc.get("UID") or acc.get("UserID") or acc.get("userId"), "uid")
    at = _require_str(
        acc.get("accessToken") or acc.get("access_token") or acc.get("AccessToken") or acc.get("token"),
        "accessToken",
    )
    rt = _require_str(
        acc.get("refreshToken") or acc.get("refresh_token") or acc.get("RefreshToken"),
        "refreshToken",
    )
    device = _require_str(acc.get("deviceId") or acc.get("device_id"), "deviceId")
    if not DEVICE_RE.fullmatch(device):
        raise ValueError("deviceId 必须是 12-20 位真实设备号")
    source = acc.get("req_source", acc.get("reqSource"))
    if isinstance(source, str) and source.strip().isdigit():
        source = int(source.strip())
    if type(source) is not int or source not in (1, 2):
        raise ValueError("req_source 必须为 1（TRAE CN）或 2（SOLO CN）")
    out = {"uid": uid, "accessToken": at, "refreshToken": rt, "deviceId": device, "req_source": source}
    if isinstance(acc.get("expiresAt"), (int, float)) and not isinstance(acc.get("expiresAt"), bool):
        out["expiresAt"] = int(acc["expiresAt"])
    if not at.startswith("eyJ") or not rt.startswith("eyJ"):
        warnings.append(f"{uid}: Token 不以 eyJ 开头，请确认是 TRAE 的 AT/RT")
    return out


def parse_trae(text: str) -> tuple[list[dict], list[str]]:
    warnings: list[str] = []
    data = _try_json(text)
    accounts: list[dict] = []
    if isinstance(data, dict):
        rows = data.get("accounts") if isinstance(data.get("accounts"), list) else None
        if rows is not None:
            accounts = rows
        elif any(k in data for k in ("accessToken", "refreshToken", "uid")):
            accounts = [data]
        else:
            raise ValueError("JSON 结构无法识别，应为账号数组")
    elif isinstance(data, list):
        accounts = data
    else:
        for idx, line in enumerate(_text_lines(text), 1):
            parts = [p.strip() for p in line.split(":")]
            if len(parts) != 5:
                raise ValueError(f"第 {idx} 行格式错误，应为「UID:AT:RT:DeviceID:ReqSource」")
            accounts.append({
                "uid": parts[0], "accessToken": parts[1], "refreshToken": parts[2],
                "deviceId": parts[3], "req_source": parts[4],
            })
    if not accounts:
        raise ValueError("没有解析到任何账号")
    out: list[dict] = []
    uids: set[str] = set()
    devices: set[str] = set()
    for i, item in enumerate(accounts, 1):
        if not isinstance(item, dict):
            raise ValueError(f"第 {i} 个账号格式错误")
        acc = _norm_trae(item, warnings)
        if acc["uid"] in uids:
            raise ValueError(f"uid 重复：{acc['uid']}")
        if acc["deviceId"] in devices:
            raise ValueError(f"deviceId 重复：{acc['deviceId']}")
        uids.add(acc["uid"])
        devices.add(acc["deviceId"])
        out.append(acc)
    return out, warnings


# ---------------------------------------------------------------- CodeArts
def _norm_codearts(acc: dict, _warnings: list[str]) -> dict:
    ak = _require_str(acc.get("ak") or acc.get("AK") or acc.get("access"), "ak")
    sk = _require_str(acc.get("sk") or acc.get("SK") or acc.get("secret"), "sk")
    for name, val in (("ak", ak), ("sk", sk)):
        if not val.isascii() or not TOKEN_RE.fullmatch(val):
            raise ValueError(f"{name} 格式无效")
    return {"ak": ak, "sk": sk}


def parse_codearts(text: str) -> tuple[list[dict], list[str]]:
    warnings: list[str] = []
    data = _try_json(text)
    accounts: list[dict] = []
    if isinstance(data, dict):
        rows = data.get("accounts") if isinstance(data.get("accounts"), list) else None
        if rows is not None:
            accounts = rows
        elif "ak" in data or "sk" in data:
            accounts = [data]
        else:
            raise ValueError("JSON 结构无法识别，应为 [{\"ak\":\"...\",\"sk\":\"...\"}]")
    elif isinstance(data, list):
        accounts = data
    else:
        for idx, line in enumerate(_text_lines(text), 1):
            parts = [p.strip() for p in line.split(":")]
            if len(parts) != 2:
                raise ValueError(f"第 {idx} 行格式错误，应为「AK:SK」或粘贴 JSON")
            accounts.append({"ak": parts[0], "sk": parts[1]})
    if not accounts:
        raise ValueError("没有解析到任何账号")
    out: list[dict] = []
    seen: set[str] = set()
    for i, item in enumerate(accounts, 1):
        if not isinstance(item, dict):
            raise ValueError(f"第 {i} 个账号格式错误")
        acc = _norm_codearts(item, warnings)
        if acc["ak"] in seen:
            raise ValueError(f"AK 重复：{acc['ak']}")
        seen.add(acc["ak"])
        out.append(acc)
    return out, warnings


PARSERS = {
    "workbuddy": parse_workbuddy,
    "qoder": parse_qoder,
    "trae": parse_trae,
    "codearts": parse_codearts,
}

_NORMALIZERS = {
    "workbuddy": _norm_workbuddy,
    "qoder": _norm_qoder,
    "trae": _norm_trae,
    "codearts": _norm_codearts,
}


def normalize_account(platform: str, acc: dict) -> dict:
    if not isinstance(acc, dict):
        raise ValueError("账号必须是对象")
    return _NORMALIZERS[platform](dict(acc), [])


def parse_accounts(platform: str, text: str) -> tuple[list[dict], list[str]]:
    if platform not in PARSERS:
        raise ValueError("未知平台")
    return PARSERS[platform](text or "")
