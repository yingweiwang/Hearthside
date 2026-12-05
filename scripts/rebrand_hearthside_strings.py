#!/usr/bin/env python3
"""Point user-facing catalogs at Hearthside without touching invite URLs."""

import json
import plistlib
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

URL_RE = re.compile(r"https?://\S+|bitchat://\S+")
BRAND_RE = re.compile(r"\b[Bb]it[Cc]hat\b")

ENGLISH = {
    "onboarding.title": "Welcome to Hearthside",
    "onboarding.subtitle": "A private family room. Nearby over Bluetooth, and still yours when you are apart.",
    "onboarding.feature.chats.title": "Your family",
    "onboarding.feature.chats.detail": "One end-to-end encrypted chat for your family. Create it, then invite people with a link or QR code.",
    "onboarding.feature.nearby.title": "Near or far",
    "onboarding.feature.nearby.detail": "When you are together, messages hop over Bluetooth. When you are apart, they travel encrypted through public relays.",
    "onboarding.feature.places.title": "History on each phone",
    "onboarding.feature.places.detail": "Every phone keeps its own encrypted archive and catches up from any other family member. Relays can forget. Your family does not have to.",
    "app_info.quick_guide.chats": "The family chat, plus private messages. Encrypted over the internet and over Bluetooth when you are together.",
    "app_info.quick_guide.nearby": "Bluetooth when you are nearby. Public relays when you are not. Public rooms stay hidden until you turn on classic rooms in Settings.",
    "app_info.quick_guide.places": "Each phone keeps an encrypted archive of messages, photos, and documents, and fills gaps from any other family member.",
    "chats.empty.title": "A private place for your family",
    "chats.empty.subtitle": "Create a family, invite people with a link or QR code, and every phone keeps its own encrypted copy of the chat.",
    "chats.empty.invite_cta": "Invite someone",
    "chats.empty.group_cta": "Create a family",
    "groups.create.title": "New family",
    "groups.create.name_header": "Family name",
    "groups.create.name_placeholder": "Family name (for example, The Riveras)",
    "groups.create.encryption_footer": "Messages, photos, and files are end-to-end encrypted. They travel over Bluetooth when you are together and through public relays when you are apart.",
    "groups.create.members_header": "Add people (optional)",
    "groups.create.no_contacts": "No one to add yet. Create the family now and invite people with a link or QR code whenever you are ready.",
    "groups.create.invite_friend_cta": "Invite someone",
    "chats.accessibility.new_group": "New family",
    "friend_invite.share_payload": "Add me (@%1$@) on Hearthside — a private family chat, nearby or apart:\n%2$@\n\nUpstream bitchat: %3$@",
    "friend_invite.error.invalid": "That doesn't look like a valid Hearthside invite link.",
    "app_info.settings.language.restart_note": "Restart Hearthside to apply the new language.",
    "app_info.settings.hide_app_switcher.subtitle": "Covers the screen when you leave Hearthside so iOS doesn't save a snapshot of your open chat. On by default; always on in Stealth Mode or when chat history is off.",
    "app_info.settings.danger.panic_note": "Erases messages, the family archive, keys, and identity from this device.",
    "app_info.settings.essentials.title": "FAMILY, SYNC & STYLE",
    "app_info.tagline": "A private room for your family",
    "onboarding.push.detail": "Alerts so messages can arrive while Hearthside is closed. They are decrypted only on your device.",
}

NEW_KEYS = {
    "hearthside.settings.classic_title": "Show classic rooms",
    "hearthside.settings.classic_subtitle": "Shows Nearby, Places, and the wallet. Leave this off for a family-only home screen. Nothing is deleted.",
    "hearthside.document.unavailable": "Documents can be shared in a family or private chat.",
    "hearthside.document.unreadable": "That document could not be read.",
    "hearthside.document.too_large": "That document is too large to send.",
    "hearthside.composer.document": "Share a document",
}

USAGE = {
    "NSBluetoothAlwaysUsageDescription": "Hearthside uses Bluetooth to reach family members who are nearby, without the internet.",
    "NSBluetoothPeripheralUsageDescription": "Hearthside uses Bluetooth to discover family members nearby.",
    "NSCameraUsageDescription": "Hearthside uses the camera to scan invite QR codes and to take photos to share with your family.",
    "NSLocationWhenInUseUsageDescription": "Hearthside uses your location only for optional features you turn on, such as location channels.",
    "NSMicrophoneUsageDescription": "Hearthside uses the microphone when you record a voice note or hold push-to-talk.",
    "NSPhotoLibraryUsageDescription": "Hearthside lets you pick photos to share with your family.",
}


def replace_brand(text: str) -> str:
    protected = []

    def hold(match: re.Match) -> str:
        protected.append(match.group(0))
        return f"\ue000{len(protected) - 1}\ue001"

    shielded = URL_RE.sub(hold, text)
    branded = BRAND_RE.sub("Hearthside", shielded)

    def restore(match: re.Match) -> str:
        return protected[int(match.group(1))]

    return re.sub(r"\ue000(\d+)\ue001", restore, branded)


def walk_strings(node):
    if isinstance(node, dict):
        if "stringUnit" in node and isinstance(node["stringUnit"], dict) and "value" in node["stringUnit"]:
            value = node["stringUnit"]["value"]
            if isinstance(value, str):
                node["stringUnit"]["value"] = replace_brand(value)
        else:
            for child in node.values():
                walk_strings(child)
    elif isinstance(node, list):
        for child in node:
            walk_strings(child)


def set_english(catalog: dict, key: str, value: str) -> None:
    entry = catalog["strings"].get(key)
    if not entry:
        return
    locs = entry.setdefault("localizations", {})
    en = locs.setdefault("en", {}).setdefault("stringUnit", {})
    en["state"] = "translated"
    en["value"] = value


def add_key(catalog: dict, key: str, value: str, locales: list[str]) -> None:
    locs = {}
    for locale in locales:
        locs[locale] = {"stringUnit": {"state": "translated", "value": value}}
    catalog["strings"][key] = {"extractionState": "manual", "localizations": locs}


def locales_of(catalog: dict) -> list[str]:
    found = set()
    for entry in catalog["strings"].values():
        found.update(entry.get("localizations", {}))
    return sorted(found)


def main() -> None:
    main_path = ROOT / "bitchat" / "Localizable.xcstrings"
    catalog = json.loads(main_path.read_text(encoding="utf-8"))
    walk_strings(catalog)
    for key, value in ENGLISH.items():
        set_english(catalog, key, value)
    # The product name is the same in every language.
    name = catalog["strings"]["app_info.app_name"]
    for loc in name["localizations"].values():
        loc["stringUnit"]["value"] = "Hearthside"
    locale_list = locales_of(catalog)
    for key, value in NEW_KEYS.items():
        add_key(catalog, key, value, locale_list)
    main_path.write_text(json.dumps(catalog, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    info_path = ROOT / "bitchat" / "Resources" / "InfoPlist.xcstrings"
    info = json.loads(info_path.read_text(encoding="utf-8"))
    walk_strings(info)
    for key, value in USAGE.items():
        set_english(info, key, value)
    info_path.write_text(json.dumps(info, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    for relative in (
        "bitchatShareExtension/Localization/Localizable.xcstrings",
        "bitchatNotificationServiceExtension/Localization/Localizable.xcstrings",
    ):
        path = ROOT / relative
        if not path.exists():
            continue
        extra = json.loads(path.read_text(encoding="utf-8"))
        walk_strings(extra)
        path.write_text(json.dumps(extra, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    print(f"locales={len(locale_list)} new_keys={len(NEW_KEYS)}")


if __name__ == "__main__":
    main()
