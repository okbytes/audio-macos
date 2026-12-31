#!/usr/bin/env python3
"""Static architecture and safety lints for Audio (macOS).

Enforces invariants that the Swift compiler alone does not catch:
- MediaPlayer closures (addTarget(handler:) and MPMediaItemArtwork) must be constructed in
  nonisolated functions so they do not inherit MainActor isolation and crash off-main
- CoreAudio listener blocks (AudioObjectAddPropertyListenerBlock) and FSEvents stream creation
  (FSEventStreamCreate) must be constructed in nonisolated functions
- Audio sources never call FileManager.default.removeItem (Move to Trash only)
- Generated *.xcodeproj files are never tracked in git
- project.yml keeps Swift 6 + MainActor default isolation + approachable concurrency
- AudioTests never touch UserDefaults.standard directly
"""

from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent
AUDIO_DIR = ROOT / "Audio"
TESTS_DIR = ROOT / "AudioTests"


def strip_swift_comments_and_strings(text: str) -> str:
    """Replace comments and string literals with spaces while preserving newlines."""
    out = []
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if ch == "/" and nxt == "/":
            while i < n and text[i] != "\n":
                out.append(" ")
                i += 1
        elif ch == "/" and nxt == "*":
            out.append("  ")
            i += 2
            depth = 1
            while i < n and depth > 0:
                if text[i] == "/" and i + 1 < n and text[i + 1] == "*":
                    depth += 1
                    out.append("  ")
                    i += 2
                elif text[i] == "*" and i + 1 < n and text[i + 1] == "/":
                    depth -= 1
                    out.append("  ")
                    i += 2
                else:
                    out.append("\n" if text[i] == "\n" else " ")
                    i += 1
        elif ch == '"':
            if text[i : i + 3] == '"""':
                out.append("   ")
                i += 3
                while i < n and text[i : i + 3] != '"""':
                    if text[i] == "\\" and i + 1 < n:
                        out.append("  ")
                        i += 2
                    else:
                        out.append("\n" if text[i] == "\n" else " ")
                        i += 1
                if i < n:
                    out.append("   ")
                    i += 3
            else:
                out.append(" ")
                i += 1
                while i < n and text[i] != '"' and text[i] != "\n":
                    if text[i] == "\\" and i + 1 < n:
                        out.append("  ")
                        i += 2
                    else:
                        out.append(" ")
                        i += 1
                if i < n and text[i] == '"':
                    out.append(" ")
                    i += 1
        else:
            out.append(ch)
            i += 1
    return "".join(out)


def line_number(text: str, pos: int) -> int:
    return text.count("\n", 0, pos) + 1


def enclosing_decl_is_nonisolated(cleaned: str, pos: int) -> bool:
    """Return True if the call site is in a nonisolated scope and not overridden by @MainActor."""
    scopes: list[tuple[str, int]] = []
    boundary = 0
    for brace in re.finditer(r"[{};]", cleaned[:pos]):
        if brace.group() == "{":
            scopes.append((cleaned[boundary : brace.start()], brace.end()))
        elif brace.group() == "}" and scopes:
            scopes.pop()
        boundary = brace.end()

    for idx in range(len(scopes) - 1, -1, -1):
        header, body_start = scopes[idx]
        next_limit = scopes[idx + 1][1] if idx + 1 < len(scopes) else pos
        closure_head = cleaned[body_start:next_limit].split("\n", 1)[0]
        if re.search(r"@MainActor\b", closure_head) and re.search(r"\bin\b", closure_head):
            return False

        declarations = list(re.finditer(r"\b(func|init|class|struct|enum|actor)\b", header))
        if declarations:
            modifiers = header[: declarations[-1].start()]
            if re.search(r"@MainActor\b", modifiers):
                return False
            if re.search(r"\bnonisolated\b", modifiers):
                return True
    return False


def check_swift_sources(errors: list[str]) -> None:
    swift_files = sorted(AUDIO_DIR.rglob("*.swift"))
    if not swift_files:
        errors.append("No Swift files found under Audio/.")
        return

    for path in swift_files:
        rel = path.relative_to(ROOT)
        raw = path.read_text(encoding="utf-8")
        cleaned = strip_swift_comments_and_strings(raw)

        # 1. MediaPlayer closures must be built in nonisolated functions/types.
        for match in re.finditer(r"\baddTarget\s*(?:\(\s*handler\s*:\s*\{|\{)", cleaned):
            if not enclosing_decl_is_nonisolated(cleaned, match.start()):
                ln = line_number(cleaned, match.start())
                errors.append(
                    f"{rel}:{ln}: MediaPlayer addTarget closure inherits MainActor isolation and crashes off-main; "
                    "build the handler in a nonisolated static function."
                )

        for match in re.finditer(r"\bMPMediaItemArtwork\s*\(", cleaned):
            if not enclosing_decl_is_nonisolated(cleaned, match.start()):
                ln = line_number(cleaned, match.start())
                errors.append(
                    f"{rel}:{ln}: MPMediaItemArtwork requestHandler inherits MainActor isolation and crashes off-main; "
                    "construct it in a nonisolated static function."
                )

        # 2. CoreAudio & FSEvents callbacks must be built in nonisolated functions.
        for match in re.finditer(r"\bFSEventStreamCreate\s*\(", cleaned):
            if not enclosing_decl_is_nonisolated(cleaned, match.start()):
                ln = line_number(cleaned, match.start())
                errors.append(
                    f"{rel}:{ln}: FSEventStreamCreate callback must be constructed in a nonisolated function."
                )

        for match in re.finditer(r"\bAudioObjectAddPropertyListener(?:Block)?\s*\(", cleaned):
            if not enclosing_decl_is_nonisolated(cleaned, match.start()):
                ln = line_number(cleaned, match.start())
                errors.append(
                    f"{rel}:{ln}: CoreAudio property listener must be registered in a nonisolated function."
                )

        # 3. Never permanently delete files via removeItem — always use trashItem.
        for match in re.finditer(r"\.removeItem\s*\(", cleaned):
            ln = line_number(cleaned, match.start())
            errors.append(
                f"{rel}:{ln}: Do not call FileManager.removeItem; Audio only moves files to Trash via trashItem."
            )


def check_git_xcodeproj(errors: list[str]) -> None:
    if not (ROOT / ".git").exists():
        return
    result = subprocess.run(
        ["git", "ls-files", "--", "*.xcodeproj/*"],
        cwd=ROOT,
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode == 0 and result.stdout.strip():
        errors.append(
            "Generated .xcodeproj files must not be committed; edit project.yml instead: "
            + ", ".join(result.stdout.strip().splitlines())
        )


def check_project_yml(errors: list[str]) -> None:
    spec_path = ROOT / "project.yml"
    if not spec_path.is_file():
        errors.append("project.yml is missing.")
        return
    text = spec_path.read_text(encoding="utf-8")
    required = [
        (r'SWIFT_VERSION:\s*["\']?6\.0["\']?', 'SWIFT_VERSION: "6.0"'),
        (r"SWIFT_DEFAULT_ACTOR_ISOLATION:\s*MainActor", "SWIFT_DEFAULT_ACTOR_ISOLATION: MainActor"),
        (r"SWIFT_APPROACHABLE_CONCURRENCY:\s*YES", "SWIFT_APPROACHABLE_CONCURRENCY: YES"),
    ]
    for pattern, label in required:
        if not re.search(pattern, text):
            errors.append(f"project.yml must define `{label}`.")


def check_test_isolation(errors: list[str]) -> None:
    if not TESTS_DIR.is_dir():
        return
    for path in sorted(TESTS_DIR.rglob("*.swift")):
        rel = path.relative_to(ROOT)
        cleaned = strip_swift_comments_and_strings(path.read_text(encoding="utf-8"))
        for match in re.finditer(r"\bUserDefaults\.standard\b", cleaned):
            ln = line_number(cleaned, match.start())
            errors.append(
                f"{rel}:{ln}: Tests must not use UserDefaults.standard; use TestFixtures.makeIsolatedDefaults()."
            )


def main() -> int:
    errors: list[str] = []
    check_swift_sources(errors)
    check_test_isolation(errors)
    check_git_xcodeproj(errors)
    check_project_yml(errors)
    if errors:
        for err in errors:
            print(f"lint-rules: {err}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
