// The drawn ink menu (InkMenuView.swift): tools and inks on one line, widths, paper and page actions on the other;
// two columns beside a side-docked island. The chosen option of each kind is circled in blue pencil.

import { useLayoutEffect, useRef, useState } from "react";
import { cssOf, customColor, inkWidths, palette, widthLabel } from "../graphite/palette.js";
import { widthStrokeWeight } from "../graphite/icons.js";
import { menuBeside, menuLimit, menuNear } from "../editor/fan.js";
import { ChromeButton, ChromeGlyph, Floating, GraphiteIcon, PencilPlusSwatch, PencilSwatch, PencilWidthStroke, SketchIn, SketchLine } from "../ui/graphite.jsx";

const papers = [["blank", "Blank"], ["ruled", "Ruled"], ["grid", "Grid"], ["dotted", "Dotted"]];

function Item({ label, id, selected, onPick, children }) {
  return (
    <ChromeButton className="menu-item" label={label} name={label} selected={selected} onTap={onPick} testID={id} circleSeed={`menu-chosen-${id}`} circleWidth={1.7}>
      <span className="menu-glyph">{children}</span>
    </ChromeButton>
  );
}

function Divider({ index, vertical }) {
  return (
    <SketchLine
      className={`menu-divider ${vertical ? "is-vertical" : ""}`}
      from={vertical ? [0, 0.5] : [0.5, 0]}
      to={vertical ? [1, 0.5] : [0.5, 1]}
      seed={`menu-divider-${index}`}
      lineWidth={1}
      ink="faint"
      roughness={0.4}
    />
  );
}

export default function InkMenu({ menu, tools, paper, showsPages, canPaste, viewport, islandVertical, lefty, onAction }) {
  const ref = useRef(null);
  const colorRef = useRef(null);
  const [size, setSize] = useState({ width: 480, height: 120 });
  const upright = menu.beside && islandVertical;
  const anchor = menu.anchor;
  const mirrored = upright ? anchor.x + anchor.width / 2 > viewport.width / 2 : lefty;
  useLayoutEffect(() => {
    const node = ref.current;
    if (!node || typeof ResizeObserver === "undefined") return undefined;
    const measure = () => {
      // The card's 8 pt padding sits around the measured items.
      const next = { width: node.offsetWidth + 16, height: node.offsetHeight + 16 };
      if (next.width) setSize((old) => (Math.abs(next.width - old.width) > 0.5 || Math.abs(next.height - old.height) > 0.5 ? next : old));
    };
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(node);
    return () => observer.disconnect();
  }, []);
  const center = menu.beside ? menuBeside(anchor, size, viewport, islandVertical) : menuNear(anchor, size, viewport, lefty);
  const limit = menuLimit(anchor, menu.beside, islandVertical, viewport);
  const inks = [...palette, ...tools.recent];
  const line = (items) => <div className={`menu-line ${upright ? "is-column" : ""}`}>{items}</div>;

  return (
    <div className="ink-menu-anchor" style={{ left: center.x - size.width / 2, top: center.y - size.height / 2 }}>
      <SketchIn edge="top" seed="ink-menu">
        <Floating shape="card" seed="floating" className="ink-menu" role="menu" aria-label="Pens and paper" data-testid="ink-menu">
          <div className="menu-scroll" style={{ maxWidth: Math.max(44, limit.width - 16), maxHeight: Math.max(44, limit.height - 16) }}>
          <div ref={ref} className={`menu-sections ${upright ? "is-columns" : ""}`} dir={mirrored ? "rtl" : "ltr"}>
            {line(
              <>
                <Item label="Pen" id="tool-pen" selected={tools.tool === "pen"} onPick={() => onAction({ kind: "tool", tool: "pen" })}>
                  <GraphiteIcon name="pencil" size={28} seed="menu-tool-pen" />
                </Item>
                <Item label="Highlighter" id="tool-highlighter" selected={tools.tool === "highlighter"} onPick={() => onAction({ kind: "tool", tool: "highlighter" })}>
                  <GraphiteIcon name="highlighter" size={28} seed="menu-tool-highlighter" />
                </Item>
                <Item label="Eraser" id="tool-eraser" selected={tools.tool === "eraser"} onPick={() => onAction({ kind: "tool", tool: "eraser" })}>
                  <GraphiteIcon name="eraser" size={28} seed="menu-tool-eraser" />
                </Item>
                <Divider index={0} vertical={upright} />
                {inks.map((ink) => (
                  <Item key={ink.key} label={ink.title} id={`color-${ink.key}`} selected={tools.ink.key === ink.key && tools.tool !== "eraser"} onPick={() => onAction({ kind: "color", ink })}>
                    <PencilSwatch color={cssOf(ink)} seed={`menu-ink-${ink.key}`} diameter={22} />
                  </Item>
                ))}
                <Item label="More colors" id="color-picker" selected={false} onPick={() => colorRef.current?.click()}>
                  <PencilPlusSwatch seed="menu-ink-picker" diameter={22} />
                </Item>
                <input
                  ref={colorRef}
                  type="color"
                  className="color-input"
                  aria-hidden="true"
                  tabIndex={-1}
                  defaultValue={`#${[tools.ink.red, tools.ink.green, tools.ink.blue].map((v) => Math.round(v * 255).toString(16).padStart(2, "0")).join("")}`}
                  onChange={(event) => {
                    const hex = event.target.value;
                    const value = parseInt(hex.slice(1), 16);
                    onAction({ kind: "color", ink: customColor(((value >> 16) & 255) / 255, ((value >> 8) & 255) / 255, (value & 255) / 255) });
                  }}
                />
              </>,
            )}
            {line(
              <>
                {inkWidths.map((w) => (
                  <Item key={w} label={`${widthLabel(w)} point`} id={`width-${w}`} selected={tools.penWidth === w} onPick={() => onAction({ kind: "width", width: w })}>
                    <PencilWidthStroke color={cssOf(tools.ink)} weight={widthStrokeWeight(w)} seed={`menu-width-${w}`} />
                  </Item>
                ))}
                <Divider index={1} vertical={upright} />
                {papers.map(([key, title]) => (
                  <Item key={key} label={`${title} paper`} id={`paper-${key}`} selected={paper === key} onPick={() => onAction({ kind: "paper", paper: key })}>
                    <ChromeGlyph kind={`paper-${key}`} size={28} seed={`menu-paper-${key}`} />
                  </Item>
                ))}
                {(canPaste || showsPages) && <Divider index={2} vertical={upright} />}
                {canPaste && (
                  <Item label="Paste" id="paste" selected={false} onPick={() => onAction({ kind: "paste" })}>
                    <ChromeGlyph kind="paste" size={28} seed="menu-paste" />
                  </Item>
                )}
                {showsPages && (
                  <>
                    <Item label="New page" id="new-page" selected={false} onPick={() => onAction({ kind: "newPage" })}>
                      <ChromeGlyph kind="newPage" size={28} seed="menu-new-page" />
                    </Item>
                    <Item label="Pages" id="page-editor" selected={false} onPick={() => onAction({ kind: "pages" })}>
                      <ChromeGlyph kind="pages" size={28} seed="menu-pages" />
                    </Item>
                  </>
                )}
              </>,
            )}
          </div>
          </div>
        </Floating>
      </SketchIn>
    </div>
  );
}
