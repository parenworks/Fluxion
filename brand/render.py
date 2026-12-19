"""Build standalone marks and a GitHub social preview from the outlined SVG."""

from pathlib import Path
from subprocess import run
from xml.etree import ElementTree as ET

HERE = Path(__file__).resolve().parent
NS = "http://www.w3.org/2000/svg"
ET.register_namespace("", NS)
source = ET.parse(HERE / "fluxion.svg").getroot()
mark = source.find(".//*[@id='mark']")
word = source.find(".//*[@id='type']")


def svg(name, width, height, body):
    return (f'<svg xmlns="{NS}" width="{width}" height="{height}" '
            f'viewBox="0 0 {width} {height}" role="img" aria-label="{name}">'
            f'<title>{name}</title>{body}</svg>\n')


def png(filename, data, width):
    run(["rsvg-convert", "-w", str(width), "-o", HERE / filename],
        input=data.encode(), check=True)


symbol = ET.tostring(mark, encoding="unicode")
icon = svg("Fluxion", 120, 120, symbol)
(HERE / "mark.svg").write_text(icon)
png("mark.png", icon, 512)

word.set("stroke", "#f6f8f8")
word.find(".//*[@cy='26']").set("fill", "#f6f8f8")
light = ET.tostring(word, encoding="unicode")
(HERE / "fluxion-dark.svg").write_text(svg("Fluxion", 476, 120, symbol + light))

# A solid surround avoids relying on a README renderer's theme detection.
badge = svg("Fluxion", 516, 140,
            '<rect width="516" height="140" rx="30" fill="#102437"/>'
            f'<g transform="translate(14,10)">{symbol}{light}</g>')
png("github.png", badge, 387)

card = svg("Fluxion: live interfaces for Common Lisp", 1280, 640, f"""
  <rect width="1280" height="640" fill="#102437"/>
  <g fill="none" stroke="#224257" stroke-width="3">
    <path d="M0 375C174 375 55 63 291 63H813"/>
    <path d="M0 425C231 425 89 98 340 98H419"/>
    <path d="M1280 191C1102 191 1218 576 967 576H438"/>
    <path d="M1280 256C1169 256 1240 536 989 536H860"/>
  </g>
  <circle cx="814" cy="63" r="7" fill="#57e4c0"/>
  <circle cx="437" cy="576" r="7" fill="#ff985f"/>
  <g transform="translate(188,153) scale(1.85)">{symbol}{light}</g>
  <text x="640" y="443" text-anchor="middle" font-family="Noto Sans" font-size="38"
        letter-spacing="1" fill="#b7d4df">Live interfaces for Common Lisp</text>
""")
png("social.png", card, 1280)
