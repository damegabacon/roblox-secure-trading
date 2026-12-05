"""Build a Roblox place file (.rbxlx) from the source folders, for people without Rojo.

    python tools/build_place.py            # writes build/TradingDemo.rbxlx

The layout matches default.project.json:
    src/shared  -> ReplicatedStorage.TradingShared   (Folder of ModuleScripts)
    src/server  -> ServerScriptService.TradingServer (Script, init.server.luau, with modules)
    src/client  -> StarterPlayerScripts.TradingClient (LocalScript)
    tests       -> ServerStorage.UnitTest            (RunUnitTest + Cases)
"""
from __future__ import annotations

import itertools
import sys
from pathlib import Path
from xml.sax.saxutils import escape

ROOT = Path(__file__).resolve().parent.parent
_ids = itertools.count()


def ref() -> str:
    return f"RBX{next(_ids):08X}"


def cdata(text: str) -> str:
    # "]]>" can't appear inside CDATA: split it across two sections.
    return "<![CDATA[" + text.replace("]]>", "]]]]><![CDATA[>") + "]]>"


def item(cls: str, name: str, props: str = "", children: list[str] | None = None) -> str:
    inner = "".join(children or [])
    return (f'<Item class="{cls}" referent="{ref()}"><Properties>'
            f'<string name="Name">{escape(name)}</string>{props}</Properties>{inner}</Item>')


def script(cls: str, name: str, source: str, children: list[str] | None = None, disabled: bool = False) -> str:
    props = f'<ProtectedString name="Source">{cdata(source)}</ProtectedString>'
    if disabled:
        props += '<bool name="Disabled">true</bool>'
    return item(cls, name, props, children)


def read(path: Path) -> str:
    return path.read_text(encoding="utf-8")


def modules_in(folder: Path) -> list[str]:
    return [script("ModuleScript", p.stem, read(p))
            for p in sorted(folder.glob("*.luau")) if not p.name.startswith("init.")]


def part(cls: str, name: str, size, position, color: int, material: int, extra: str = "") -> str:
    x, y, z = position
    props = (
        '<bool name="Anchored">true</bool><bool name="Locked">true</bool>'
        f'<Vector3 name="size"><X>{size[0]}</X><Y>{size[1]}</Y><Z>{size[2]}</Z></Vector3>'
        f'<CoordinateFrame name="CFrame"><X>{x}</X><Y>{y}</Y><Z>{z}</Z>'
        '<R00>1</R00><R01>0</R01><R02>0</R02><R10>0</R10><R11>1</R11><R12>0</R12>'
        '<R20>0</R20><R21>0</R21><R22>1</R22></CoordinateFrame>'
        f'<Color3uint8 name="Color3uint8">{color}</Color3uint8>'
        f'<token name="Material">{material}</token>{extra}'
    )
    return item(cls, name, props)


def build(out: Path) -> None:
    src, tests = ROOT / "src", ROOT / "tests"
    smooth_plastic = 272
    workspace = item("Workspace", "Workspace", children=[
        part("Part", "Baseplate", (256, 4, 256), (0, -2, 0), 0xFF3A4150, smooth_plastic),
        part("SpawnLocation", "SpawnLocation", (12, 1, 12), (0, 0.5, 0), 0xFF4E92FF, smooth_plastic,
             '<bool name="Neutral">true</bool><float name="Duration">0</float>'),
    ])
    replicated = item("ReplicatedStorage", "ReplicatedStorage", children=[
        item("Folder", "TradingShared", children=modules_in(src / "shared")),
    ])
    server = item("ServerScriptService", "ServerScriptService", children=[
        script("Script", "TradingServer", read(src / "server" / "init.server.luau"), modules_in(src / "server")),
        script("Script", "RunTests",
               "-- Enable this Script and press Play to run the unit tests (results in Output).\n"
               "require(game:GetService(\"ServerStorage\").UnitTest.RunUnitTest)()\n",
               disabled=True),
    ])
    storage = item("ServerStorage", "ServerStorage", children=[
        item("Folder", "UnitTest", children=[
            script("ModuleScript", "RunUnitTest", read(tests / "RunUnitTest.luau")),
            item("Folder", "Cases", children=modules_in(tests / "Cases")),
        ]),
    ])
    starter = item("StarterPlayer", "StarterPlayer", children=[
        item("StarterPlayerScripts", "StarterPlayerScripts", children=[
            script("LocalScript", "TradingClient", read(src / "client" / "init.client.luau")),
        ]),
    ])
    xml = ('<roblox xmlns:xmime="http://www.w3.org/2005/05/xmlmime" '
           'xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" '
           'xsi:noNamespaceSchemaLocation="http://www.roblox.com/roblox.xsd" version="4">'
           + workspace + replicated + server + storage + starter + "</roblox>")
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(xml, encoding="utf-8", newline="\n")  # keep scripts LF on Windows
    print(f"Wrote {out.relative_to(ROOT)} ({out.stat().st_size // 1024} KB)")


if __name__ == "__main__":
    build(Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "build" / "TradingDemo.rbxlx")
