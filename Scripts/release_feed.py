"""정식·베타 릴리스의 빌드 번호·산출물 정보·Sparkle 피드 검증."""

import argparse
import base64
import hashlib
import json
import re
import xml.etree.ElementTree as ET
from datetime import datetime, timezone
from email.utils import format_datetime
from pathlib import Path


SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
TASKBAR = "https://github.com/kimchanhyung98/taskbar/release"
RELEASES = "https://github.com/kimchanhyung98/taskbar/releases"
FEED_URL = "https://taskbar.chanhyung.kim/appcast.xml"
ET.register_namespace("sparkle", SPARKLE)
ET.register_namespace("taskbar", TASKBAR)


def version_parts(value):
    match = re.fullmatch(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-beta\.([1-9][0-9]*))?", value)
    if not match:
        raise ValueError("버전은 X.Y.Z 또는 X.Y.Z-beta.N이어야 합니다.")
    major, minor, patch, beta = match.groups()
    return (int(major), int(minor), int(patch), 0 if beta else 1, int(beta or 0))


def key_bytes(value, length):
    if len(base64.b64decode(value, validate=True)) != length:
        raise ValueError("업데이트 키 또는 서명 길이가 올바르지 않습니다.")


def validate_metadata(data):
    data = {**data, "archiveFormat": data.get("archiveFormat", "zip")}
    version_parts(data["version"])
    if data["archiveFormat"] not in ("dmg", "zip"):
        raise ValueError("업데이트 파일은 DMG 또는 기존 ZIP이어야 합니다.")
    if type(data["build"]) is not int or data["build"] <= 0:
        raise ValueError("빌드 번호는 양의 정수여야 합니다.")
    if type(data["length"]) is not int or data["length"] <= 0:
        raise ValueError("빈 업데이트 파일입니다.")
    key_bytes(data["publicKey"], 32)
    key_bytes(data["signature"], 64)
    if not re.fullmatch(r"[a-f0-9]{64}", data["sha256"]):
        raise ValueError("SHA-256 값이 올바르지 않습니다.")
    if not re.fullmatch(r"[0-9]+\.[0-9]+(?:\.[0-9]+)?", data["minimumSystemVersion"]):
        raise ValueError("최소 macOS 버전이 올바르지 않습니다.")
    return data


def archive_hash(path):
    # 큰 업데이트 파일을 메모리에 한 번에 올리지 않고 순차적으로 검증.
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def archive_url(version, archive_format="dmg"):
    return f"{RELEASES}/download/v{version}/Taskbar-{version}.{archive_format}"


def read_feed(path):
    if not path.exists():
        root = ET.Element("rss", version="2.0")
        channel = ET.SubElement(root, "channel")
        ET.SubElement(channel, "title").text = "Taskbar"
        ET.SubElement(channel, "description").text = "Taskbar updates"
        return root, []
    root = ET.parse(path).getroot()
    channel = root.find("channel")
    if root.tag != "rss" or channel is None:
        raise ValueError("기존 업데이트 피드 형식이 올바르지 않습니다.")
    items = []
    for item in channel.findall("item"):
        enclosure = item.find("enclosure")
        if enclosure is None:
            raise ValueError("기존 피드의 업데이트 파일 정보가 없습니다.")
        data = validate_metadata({
            "version": item.findtext(f"{{{SPARKLE}}}shortVersionString"),
            "build": int(item.findtext(f"{{{SPARKLE}}}version")),
            "minimumSystemVersion": item.findtext(f"{{{SPARKLE}}}minimumSystemVersion"),
            "publicKey": item.findtext(f"{{{TASKBAR}}}publicKey"),
            "sha256": item.findtext(f"{{{TASKBAR}}}sha256"),
            "signature": enclosure.get(f"{{{SPARKLE}}}edSignature"),
            "length": int(enclosure.get("length")),
        })
        archive_format = next((kind for kind in ("dmg", "zip")
                               if enclosure.get("url") == archive_url(data["version"], kind)), None)
        if archive_format is None:
            raise ValueError("다른 제품의 업데이트 파일을 사용할 수 없습니다.")
        data["archiveFormat"] = archive_format
        channels = [entry.text for entry in item.findall(f"{{{SPARKLE}}}channel")]
        expected_channels = ["beta"] if version_parts(data["version"])[3] == 0 else []
        if channels != expected_channels:
            raise ValueError("버전과 업데이트 채널이 일치하지 않습니다.")
        items.append(data)
    if len({item["version"] for item in items}) != len(items) or len({item["build"] for item in items}) != len(items):
        raise ValueError("피드에 중복 버전 또는 빌드 번호가 있습니다.")
    return root, items


def plan(items, releases, tag, floor, public_key):
    version = tag.removeprefix("v")
    if tag != f"v{version}":
        raise ValueError("릴리스 태그는 vX.Y.Z 또는 vX.Y.Z-beta.N이어야 합니다.")
    prerelease = version_parts(version)[3] == 0
    key_bytes(public_key, 32)
    if any(item["publicKey"] != public_key for item in items):
        raise ValueError("게시한 업데이트의 Sparkle 키를 변경할 수 없습니다.")
    published = {release["tag_name"] for release in releases if not release["draft"]}
    existing = next((release for release in releases if release["tag_name"] == tag), None)
    # 초안 업로드 또는 공개 후 피드 게시에 실패한 릴리스를 먼저 복구.
    pending = {release["tag_name"] for release in releases} - {f"v{item['version']}" for item in items} - {tag}
    if pending:
        raise ValueError(f"먼저 해당 태그의 배포를 재실행하세요: {', '.join(sorted(pending))}")
    current = next((item for item in items if item["version"] == version), None)
    if current and tag not in published:
        raise ValueError("피드에 있는 버전의 GitHub 릴리스가 사라졌습니다.")
    if tag not in published and any(version_parts(item["version"]) >= version_parts(version) for item in items):
        raise ValueError("기존 릴리스보다 높은 버전을 지정하세요.")
    if existing is not None and existing["prerelease"] != prerelease:
        raise ValueError("태그와 GitHub 릴리스의 시험판 표시가 일치하지 않습니다.")
    return {"version": version, "build": current["build"] if current else max([floor] + [item["build"] for item in items]) + 1,
            "reuse": existing is not None, "prerelease": prerelease,
            "archiveFormat": current["archiveFormat"] if current else "dmg"}


def publish(source, metadata, archive, output, public_key):
    data = validate_metadata(metadata)
    if data["publicKey"] != public_key:
        raise ValueError("배포 키와 파일의 공개 키가 다릅니다.")
    if (archive.suffix != f".{data['archiveFormat']}" or archive.stat().st_size != data["length"]
            or archive_hash(archive) != data["sha256"]):
        raise ValueError("업데이트 파일이 서명 당시의 파일과 다릅니다.")
    root, items = read_feed(source)
    channel = root.find("channel")
    link = channel.find("link")
    if link is None:
        link = ET.SubElement(channel, "link")
    link.text = FEED_URL
    current = next((item for item in items if item["version"] == data["version"]), None)
    if any(item["publicKey"] != public_key for item in items):
        raise ValueError("기존 피드의 공개 키가 다릅니다.")
    if current:
        if current != data:
            raise ValueError("이미 공개된 버전의 파일 또는 빌드 번호를 바꿀 수 없습니다.")
    else:
        if any(item["build"] >= data["build"] or version_parts(item["version"]) >= version_parts(data["version"]) for item in items):
            raise ValueError("버전과 빌드 번호는 이전 릴리스보다 높아야 합니다.")
        item = ET.Element("item")
        ET.SubElement(item, "title").text = f"Taskbar {data['version']}"
        ET.SubElement(item, "pubDate").text = format_datetime(datetime.now(timezone.utc))
        if version_parts(data["version"])[3] == 0:
            ET.SubElement(item, f"{{{SPARKLE}}}channel").text = "beta"
        for field, value in (("version", data["build"]), ("shortVersionString", data["version"]),
                             ("minimumSystemVersion", data["minimumSystemVersion"]),
                             ("fullReleaseNotesLink", f"{RELEASES}/tag/v{data['version']}")):
            ET.SubElement(item, f"{{{SPARKLE}}}{field}").text = str(value)
        for field in ("publicKey", "sha256"):
            ET.SubElement(item, f"{{{TASKBAR}}}{field}").text = data[field]
        ET.SubElement(item, "enclosure", url=archive_url(data["version"], data["archiveFormat"]), length=str(data["length"]),
                      type="application/octet-stream", **{f"{{{SPARKLE}}}edSignature": data["signature"]})
        channel.append(item)
    output.parent.mkdir(parents=True, exist_ok=True)
    ET.indent(root)
    ET.ElementTree(root).write(output, encoding="utf-8", xml_declaration=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    planning = commands.add_parser("plan")
    for name in ("feed", "releases", "tag", "public-key"):
        planning.add_argument(f"--{name}", required=True)
    planning.add_argument("--floor", type=int, required=True)
    manifest = commands.add_parser("manifest")
    for name in ("version", "build", "archive", "minimum-system-version", "public-key", "signature", "output"):
        manifest.add_argument(f"--{name}", required=True)
    publishing = commands.add_parser("publish")
    for name in ("feed", "manifest", "archive", "output", "public-key"):
        publishing.add_argument(f"--{name}", required=True)
    args = parser.parse_args()
    if args.command == "plan":
        _, items = read_feed(Path(args.feed))
        print(json.dumps(plan(items, json.loads(Path(args.releases).read_text()), args.tag, args.floor, args.public_key)))
    elif args.command == "manifest":
        archive = Path(args.archive)
        data = validate_metadata({"version": args.version, "build": int(args.build),
                                  "archiveFormat": archive.suffix.removeprefix("."),
                                  "length": archive.stat().st_size, "sha256": archive_hash(archive),
                                  "minimumSystemVersion": args.minimum_system_version,
                                  "publicKey": args.public_key, "signature": args.signature})
        Path(args.output).write_text(json.dumps(data, indent=2) + "\n")
    else:
        publish(Path(args.feed), json.loads(Path(args.manifest).read_text()), Path(args.archive),
                Path(args.output), args.public_key)


if __name__ == "__main__":
    main()
