#!/usr/bin/env python3
"""Inject new MusicPlayer Swift sources into Cassette.xcodeproj until xcodegen runs on a Mac."""

from __future__ import annotations

import hashlib
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[1]
PBX = ROOT / "Cassette.xcodeproj" / "project.pbxproj"

# (filename, include_in_mac)
NEW_FILES = [
    ("AppGroup.swift", True),
    ("FavoritesStore.swift", True),
    ("BookProgressStore.swift", True),
    ("MediaLibraryStore.swift", True),
    ("CarPlaySceneDelegate.swift", False),
]


def uid(seed: str) -> str:
    return hashlib.md5(seed.encode()).hexdigest()[:24].upper()


def main() -> None:
    text = PBX.read_text()
    if "FavoritesStore.swift" in text:
        print("pbxproj already contains FavoritesStore.swift")
        return

    file_refs = []
    build_ios = []
    build_mac = []
    group_children = []

    for name, on_mac in NEW_FILES:
        ref = uid(f"fileRef:{name}")
        ios_build = uid(f"iosBuild:{name}")
        mac_build = uid(f"macBuild:{name}")
        file_refs.append(
            f"\t\t{ref} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = {name}; sourceTree = \"<group>\"; }};"
        )
        build_ios.append(
            f"\t\t{ios_build} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {ref} /* {name} */; }};"
        )
        if on_mac:
            build_mac.append(
                f"\t\t{mac_build} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {ref} /* {name} */; }};"
            )
        group_children.append(f"\t\t\t\t{ref} /* {name} */,")

    # Insert PBXBuildFile entries
    text = text.replace(
        "/* End PBXBuildFile section */",
        "\n".join(build_ios + build_mac) + "\n/* End PBXBuildFile section */",
    )
    text = text.replace(
        "/* End PBXFileReference section */",
        "\n".join(file_refs) + "\n/* End PBXFileReference section */",
    )

    # MusicPlayer group children — insert before Assets
    text = text.replace(
        "\t\t\t\t9F152BF1446806D5C1FD3706 /* AppModel.swift */,\n\t\t\t\t1F2F62DAF5F3A0F4A69D3C40 /* Assets.xcassets */,",
        "\t\t\t\t9F152BF1446806D5C1FD3706 /* AppModel.swift */,\n"
        + "\n".join(group_children)
        + "\n\t\t\t\t1F2F62DAF5F3A0F4A69D3C40 /* Assets.xcassets */,",
    )

    # Sources build phases: Cassette (iOS) then CassetteMac
    # Identify by PRODUCT names nearby is hard; match both Sources sections by existing files.
    def inject_sources(section_marker: str, builds: list[str]) -> None:
        nonlocal text
        # Find Sources phase that contains MusicPlayerApp and inject before End
        pattern = re.compile(
            r"(isa = PBXSourcesBuildPhase;\n\t\t\tbuildActionMask = \d+;\n\t\t\tfiles = \(\n)(.*?)(\n\t\t\t\);)",
            re.S,
        )
        matches = list(pattern.finditer(text))
        if len(matches) < 2:
            raise SystemExit(f"expected 2 Sources phases, found {len(matches)}")
        # Heuristic: first Sources phase is CassetteMac or Cassette depending on file order.
        # In this project Mac phase is listed first in earlier read... check content.
        for match in matches:
            block = match.group(2)
            is_mac = "3083235E78097B70F7072204" in block  # LibraryStore in Mac from earlier dump
            # From read: first Sources at 169 has 76790109... second has 3083235E
            # Actually first block in file order: B4489F4E is Cassette iOS (76790109)
            pass

        # Safer: inject into BOTH phases appropriately by matching unique build file ids already present
        # Cassette iOS uses 7679010937D38C1D9A2F5A8D LibraryStore
        # CassetteMac uses 3083235E78097B70F7072204 LibraryStore
        ios_lines = "\n".join(
            f"\t\t\t\t{uid(f'iosBuild:{name}')} /* {name} in Sources */,"
            for name, _ in NEW_FILES
        )
        mac_lines = "\n".join(
            f"\t\t\t\t{uid(f'macBuild:{name}')} /* {name} in Sources */,"
            for name, on_mac in NEW_FILES
            if on_mac
        )
        text = text.replace(
            "\t\t\t\t7679010937D38C1D9A2F5A8D /* LibraryStore.swift in Sources */,",
            ios_lines + "\n\t\t\t\t7679010937D38C1D9A2F5A8D /* LibraryStore.swift in Sources */,",
        )
        text = text.replace(
            "\t\t\t\t3083235E78097B70F7072204 /* LibraryStore.swift in Sources */,",
            mac_lines + "\n\t\t\t\t3083235E78097B70F7072204 /* LibraryStore.swift in Sources */,",
        )

    inject_sources("", [])

    # Bump marketing version in build settings if present
    text = text.replace("MARKETING_VERSION = 1.0.0;", "MARKETING_VERSION = 1.1.0;")
    text = text.replace("CURRENT_PROJECT_VERSION = 2;", "CURRENT_PROJECT_VERSION = 3;")

    PBX.write_text(text)
    print("Updated", PBX)


if __name__ == "__main__":
    main()
