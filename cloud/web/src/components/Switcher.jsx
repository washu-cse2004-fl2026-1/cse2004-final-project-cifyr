// The binder's index (NotebookSwitcherView.swift): a torn pad sheet taped over the page with a search line, one
// place at a time (the front, a section, a search), and a footer. It is where notebooks are made and filed.

import { useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { countLabel, folderPath, groups as indexGroups, inkForFolder, notebookDetail, notebookIcon, placeTitle } from "../binderIndex.js";
import { colorNamed, cssOf, folderInks } from "../graphite/palette.js";
import { quickNotesLabel, shortcutKey } from "../editor/input.js";
import { CircleMark, Floating, GraphiteIcon, GraphiteSheet, SketchLine } from "../ui/graphite.jsx";

const finePointer = () => typeof matchMedia === "function" && matchMedia("(pointer: fine)").matches;

// NotebookSwitcherView's ViewThatFits: the whole hint, else the short one, else none.
function FooterHint() {
  const key = useMemo(() => shortcutKey(), []);
  const ref = useRef(null);
  const [fit, setFit] = useState(0);
  const hints = [`${key}K closes · ${quickNotesLabel(key)} quick notes`, `${key}K closes`, ""];
  useLayoutEffect(() => {
    const node = ref.current;
    if (node && node.scrollWidth > node.clientWidth + 1 && fit < 2) setFit(fit + 1);
  }, [fit]);
  return <span ref={ref} className="footer-hint">{hints[fit]}</span>;
}

function GroupHeading({ title, action }) {
  return (
    <div className="index-heading">
      <span role="heading" aria-level={3} aria-label={title}>{title.toLowerCase()}</span>
      <SketchLine className="index-heading-rule" seed={`heading-${title}`} lineWidth={0.8} ink="faint" roughness={0.3} />
      {action && (
        <button type="button" className="index-heading-action" onClick={action.onClick} data-testid={action.testID}>{action.label}</button>
      )}
    </div>
  );
}

// The footer's share menu (NotebookSwitcherView.shareMenu): people first, since the files below it are copies and this
// is the notebook itself, written in together live.
function ShareMenu({ notebook, canShareWithPeople, preparing, onPeople, onPDF, onEtch, onClose }) {
  const item = (label, icon, testID, action, busy = false) => (
    <button type="button" role="menuitem" className="share-menu-item" disabled={!!preparing} onClick={action} data-testid={testID}>
      <GraphiteIcon name={icon} size={22} ink="graphiteSoft" seed={`share-menu-${testID}`} />
      <span>{busy ? "preparing…" : label}</span>
    </button>
  );
  return (
    <>
      <div className="row-menu-scrim" onClick={() => !preparing && onClose()} />
      <Floating shape="card" seed="share-menu" className="share-menu" role="menu" data-testid="switcher-share-menu">
        <span className="share-menu-title">{notebook?.name ?? ""}</span>
        {canShareWithPeople && item("share with people…", "sync", "share-menu-people", onPeople)}
        {canShareWithPeople && <SketchLine className="share-menu-rule" seed="share-menu-rule" lineWidth={0.8} ink="faint" roughness={0.3} />}
        {item("send a pdf copy…", "pdf", "share-menu-export-pdf", onPDF, preparing === "pdf")}
        {item("send an etch copy", "notebooks", "share-menu-etch", onEtch)}
      </Floating>
    </>
  );
}

// Who a notebook is shared with, and adding someone by their Google address (ShareNotebookSheet).
function SharePeople({ notebook, sharing, onCancel }) {
  const [members, setMembers] = useState(null);
  const [email, setEmail] = useState("");
  const [role, setRole] = useState("edit");
  const [busy, setBusy] = useState(false);
  const [problem, setProblem] = useState(null);
  useEffect(() => {
    let cancelled = false;
    sharing.members(notebook.id)
      .then((list) => !cancelled && setMembers(list))
      .catch((err) => {
        console.error("couldn't read who a notebook is shared with", { notebookID: notebook.id, err });
        if (!cancelled) { setMembers([]); setProblem(err.message); }
      });
    return () => { cancelled = true; };
  }, [sharing, notebook.id]);
  const run = async (work) => {
    setBusy(true);
    try {
      setMembers(await work());
      setProblem(null);
    } catch (err) {
      console.error("sharing a notebook failed", { notebookID: notebook.id, err });
      setProblem(err.message);
    }
    setBusy(false);
  };
  const address = email.trim();
  const add = () => address.includes("@") && !busy && run(async () => {
    const list = await sharing.share(notebook.id, { email: address, role, name: notebook.name });
    setEmail("");
    return list;
  });
  return (
    <Sheet title={`Share ${notebook.name}`} onCancel={onCancel} onDone={onCancel} doneLabel="Done">
      <input className="etch-field" type="email" autoFocus value={email} placeholder="their Google email" aria-label="their Google email"
        autoCapitalize="none" autoCorrect="off" spellCheck={false} onChange={(e) => setEmail(e.target.value)} onKeyDown={(e) => e.key === "Enter" && add()}
        data-testid="share-email" />
      <div className="share-roles" role="radiogroup" aria-label="They can">
        {[["edit", "Edit"], ["view", "View"]].map(([value, label]) => (
          <button key={value} type="button" role="radio" aria-checked={role === value} className={`share-role ${role === value ? "is-chosen" : ""}`} onClick={() => setRole(value)}>{label}</button>
        ))}
      </div>
      <button type="button" className="primary-button" disabled={busy || !address.includes("@")} onClick={add} data-testid="share-add">{busy ? "Sharing…" : "Share"}</button>
      <p className="settings-note">They&rsquo;ll find it under Shared with you once they sign in to Etch with that Google account. Edit lets them write in it with you, live; View lets them watch.</p>
      <div className="sheet-label">shared with
        {members === null ? <p className="settings-note">Loading…</p> : members.length === 0 ? <p className="settings-note">Nobody yet</p> : (
          <ul className="share-members">
            {members.map((m) => (
              <li key={m.email} className="share-member" data-testid="share-member">
                <span className="share-member-email">{m.email}</span>
                <select value={m.role} aria-label={`What ${m.email} can do`} disabled={busy}
                  onChange={(e) => (e.target.value === "remove"
                    ? run(() => sharing.unshare(notebook.id, m.email))
                    : run(() => sharing.share(notebook.id, { email: m.email, role: e.target.value, name: notebook.name })))}>
                  <option value="edit">Can edit</option>
                  <option value="view">Can view</option>
                  <option value="remove">Remove</option>
                </select>
              </li>
            ))}
          </ul>
        )}
      </div>
      {problem && <p className="share-problem" role="alert" data-testid="share-problem">{problem}</p>}
    </Sheet>
  );
}

// What can be written and drawn here (InkCommandListSheet), the web's share of it.
const helpGestures = [
  ["Loop to select", "Draw a loop around ink, then drag it, or tap it for its buttons."],
  ["Scribble to erase", "Scribble loops or a zigzag over ink and lift."],
  ["Hold to snap a shape", "Draw a rough line, box, circle or arrow with a pen and keep still until it snaps."],
  ["Draw the menu", "Draw a long, flat line in open space, then tap it."],
  ["Next color", "Draw two short lines, ||, in open space, then tap them."],
  ["Type", "Tap Aa on the island, type, and press Return: it's written on the page in pencil."],
  ["Undo and redo", "Cmd/Ctrl-Z and Shift-Cmd/Ctrl-Z, or tap the page with two fingers to undo and three to redo."],
  ["The dog-ear", "Lift the folded top-right corner for every notebook. Cmd/Ctrl-K opens it from the keyboard."],
  ["On the iPad too", "Loop a written word like pages or blue, write = to solve math, and learn your own hand."],
];

function Help({ onCancel }) {
  return (
    <Sheet title="What you can write" onCancel={onCancel} onDone={onCancel} doneLabel="Done">
      <dl className="help-list" data-testid="switcher-help-sheet">
        {helpGestures.map(([title, how]) => (
          <div key={title} className="help-item"><dt>{title}</dt><dd>{how}</dd></div>
        ))}
      </dl>
    </Sheet>
  );
}

function RowMenu({ items, id }) {
  const [open, setOpen] = useState(false);
  const [sub, setSub] = useState(null);
  return (
    <div className="row-menu">
      <button type="button" className="row-more" aria-label="More" aria-haspopup="menu" aria-expanded={open} data-testid="switcher-row-more" onClick={() => { setOpen(!open); setSub(null); }}>
        <GraphiteIcon name="more" size={22} ink="graphiteSoft" seed={`row-more-${id}`} />
      </button>
      {open && (
        <>
          <div className="row-menu-scrim" onClick={() => setOpen(false)} />
          <Floating shape="card" seed="row-menu" weightLine={false} className="row-menu-card" role="menu">
            {(sub ? sub.items : items).map((item) => (
              <button
                key={item.label}
                type="button"
                role="menuitem"
                className={`row-menu-item ${item.destructive ? "is-destructive" : ""}`}
                onClick={() => {
                  if (item.items) setSub(item);
                  else {
                    setOpen(false);
                    item.action();
                  }
                }}
              >
                {item.dot && <span className="row-menu-dot" style={{ background: item.dot }} />}
                <span>{item.label}</span>
                {item.checked && <span className="row-menu-check">✓</span>}
                {item.items && <span className="row-menu-check">›</span>}
              </button>
            ))}
          </Floating>
        </>
      )}
    </div>
  );
}

function Row({ row, title, detail, icon, current, highlighted, chevron, ink, menu, onChoose, keyboard, testID, label }) {
  return (
    <div className="index-row-wrap">
      <button
        type="button"
        className={`index-row ${highlighted && !current && keyboard ? "is-highlighted" : ""} ${menu ? "has-menu" : ""}`}
        onClick={onChoose}
        aria-current={current || undefined}
        aria-label={label}
        data-testid={testID}
      >
        <GraphiteIcon name={icon} size={24} ink="graphiteSoft" seed={row.id} className="index-row-icon" />
        <span className="index-row-title" style={ink ? { color: ink } : undefined}>{title}</span>
        <span className="index-row-space" />
        {detail && <span className="index-row-detail">{detail}</span>}
        {chevron && <GraphiteIcon name="back" size={18} ink="graphiteSoft" seed={`chevron-${row.id}`} flip className="index-row-chevron" />}
        {current && <CircleMark seed={`current-${row.id}`} />}
      </button>
      {menu}
    </div>
  );
}

export function Sheet({ title, onCancel, onDone, doneLabel, doneDisabled, children }) {
  return (
    <div className="sheet-scrim" onPointerDown={(e) => e.target === e.currentTarget && onCancel()}>
      <Floating shape="card" seed="sheet" weightLine={false} className="form-sheet" role="dialog" aria-label={title}>
        <header className="form-sheet-bar">
          <button type="button" className="sheet-text-button" onClick={onCancel}>Cancel</button>
          <h2>{title}</h2>
          {onDone ? (
            <button type="button" className="sheet-text-button is-strong" disabled={doneDisabled} onClick={onDone}>{doneLabel}</button>
          ) : <span />}
        </header>
        <div className="form-sheet-body">{children}</div>
      </Floating>
    </div>
  );
}

function NameEntry({ title, prompt, initial = "", onSave, onCancel }) {
  const [name, setName] = useState(initial);
  return (
    <Sheet title={title} onCancel={onCancel} onDone={() => onSave(name.trim())} doneLabel="Save" doneDisabled={!name.trim()}>
      <input className="etch-field" autoFocus value={name} placeholder={prompt} aria-label={prompt} onChange={(e) => setName(e.target.value)}
        onKeyDown={(e) => e.key === "Enter" && name.trim() && onSave(name.trim())} />
    </Sheet>
  );
}

const paperSamples = ["blank", "ruled", "grid", "dotted"];

function PaperSample({ paper, chosen, onPick }) {
  return (
    <button type="button" className={`paper-sample paper-${paper} ${chosen ? "is-chosen" : ""}`} onClick={onPick} aria-label={paper[0].toUpperCase() + paper.slice(1)} aria-pressed={chosen}>
      <span className="paper-sample-tile" />
      <span className="paper-sample-name">{paper}</span>
    </button>
  );
}

function NewNotebook({ library, folderID, initialName, onCreate, onCancel }) {
  const suggestion = `Notebook ${library.notebooks.filter((n) => !n.isQuickNote && !n.sharedFrom).length + 1}`;
  const [name, setName] = useState(initialName);
  const [mode, setMode] = useState("pages");
  const [folder, setFolder] = useState(folderID ?? "");
  const [paper, setPaper] = useState("blank");
  const [busy, setBusy] = useState(false);
  const create = async () => {
    setBusy(true);
    try {
      await onCreate({ name: name.trim() || suggestion, folderID: folder || null, layoutMode: mode, paper });
    } finally {
      setBusy(false);
    }
  };
  return (
    <Sheet title="New Notebook" onCancel={onCancel} onDone={create} doneLabel="Create" doneDisabled={busy}>
      <label className="sheet-label">name
        <input className="etch-field" autoFocus value={name} placeholder={suggestion} aria-label="Notebook name" onChange={(e) => setName(e.target.value)} onKeyDown={(e) => e.key === "Enter" && create()} />
      </label>
      <div className="sheet-label">type
        <div className="mode-options">
          {[["pages", "Pages", "Portrait sheets that continue as you scroll."], ["canvas", "Canvas", "A borderless workspace that grows with your ideas."]].map(([key, title, caption]) => (
            <button key={key} type="button" className={`mode-option ${mode === key ? "is-chosen" : ""}`} aria-pressed={mode === key} onClick={() => setMode(key)}>
              <strong>{title}</strong>
              <span>{caption}</span>
            </button>
          ))}
        </div>
      </div>
      <label className="sheet-label">section
        <select className="etch-field" value={folder} onChange={(e) => setFolder(e.target.value)}>
          <option value="">Loose sheets</option>
          {library.folders.map((f) => <option key={f.id} value={f.id}>{folderPath(library.folders, f.id)}</option>)}
        </select>
      </label>
      {mode === "pages" && (
        <div className="sheet-label">paper
          <div className="paper-samples">
            {paperSamples.map((p) => <PaperSample key={p} paper={p} chosen={paper === p} onPick={() => setPaper(p)} />)}
          </div>
        </div>
      )}
    </Sheet>
  );
}

function Settings({ account, onSignOut, onCancel }) {
  return (
    <Sheet title="Settings" onCancel={onCancel}>
      <div className="sheet-label">sync account
        <p className="settings-account">{account?.email ?? account?.userID ?? "Signed in"}</p>
        <button type="button" className="primary-button" onClick={onSignOut}>Sign out</button>
      </div>
      <p className="settings-note">Writing hand, the math engine and your learned handwriting are set on the iPad.</p>
    </Sheet>
  );
}

export default function Switcher({
  library, currentID, phone, maxListHeight, account, onOpen, onClose, onCreateNotebook, onCreateFolder, onUpdateNotebook, onUpdateFolder,
  onImportPDF, onExportPDF, sharing, showStatus = () => {}, onSignOut, focusSearch,
}) {
  const [query, setQuery] = useState("");
  const [shareOpen, setShareOpen] = useState(false);
  const [preparing, setPreparing] = useState(null);
  const fileRef = useRef(null);
  const [place, setPlace] = useState({ kind: "front" });
  const [highlighted, setHighlighted] = useState(null);
  const [sheet, setSheet] = useState(null);
  const searchRef = useRef(null);
  const keyboard = useMemo(() => finePointer(), []);
  const groups = useMemo(() => indexGroups(library, { current: currentID, place, query }), [library, currentID, place, query]);
  const rows = groups.flatMap((g) => g.rows);
  const highlight = rows.some((r) => r.id === highlighted) ? highlighted : rows[0]?.id ?? null;

  useEffect(() => {
    if (focusSearch) searchRef.current?.focus();
  }, [focusSearch]);

  const stepInto = (folderID) => {
    setQuery("");
    setPlace({ kind: "folder", folderID });
  };

  const choose = (row) => {
    switch (row.kind) {
      case "quickNotes":
      case "current":
      case "notebook":
        if (row.notebook.id === currentID) onClose();
        else onOpen(row.notebook);
        break;
      case "folder": stepInto(row.folderID); break;
      case "newNotebook": setSheet({ kind: "new", folderID: row.folderID, name: "" }); break;
      case "newNamed": setSheet({ kind: "new", folderID: place.kind === "folder" ? place.folderID : null, name: row.name }); break;
      case "recentlyDeleted": setQuery(""); setPlace({ kind: "deleted" }); break;
      default: break;
    }
  };

  const onKeyDown = (event) => {
    if (sheet) return;
    if (event.key === "ArrowDown" || event.key === "ArrowUp") {
      event.preventDefault();
      if (!rows.length) return;
      const step = event.key === "ArrowDown" ? 1 : -1;
      const index = rows.findIndex((r) => r.id === highlight);
      const from = index >= 0 ? index : step > 0 ? -1 : rows.length;
      setHighlighted(rows[(from + step + rows.length) % rows.length].id);
    } else if (event.key === "Enter") {
      const row = rows.find((r) => r.id === highlight);
      if (row) {
        event.preventDefault();
        choose(row);
      }
    } else if (event.key === "Escape") {
      event.preventDefault();
      if (query) setQuery("");
      else if (place.kind !== "front") setPlace({ kind: "front" });
      else onClose();
    }
  };

  const notebookMenu = (n) => {
    if (n.sharedFrom) return null;
    const items = [
      { label: "Rename", action: () => setSheet({ kind: "rename", notebook: n }) },
      {
        label: "Move to Section",
        items: [
          { label: "Loose sheets", checked: !n.folderID, action: () => onUpdateNotebook(n, { folderID: null }) },
          ...library.folders
            .map((f) => ({ f, path: folderPath(library.folders, f.id) }))
            .sort((a, b) => a.path.localeCompare(b.path))
            .map(({ f, path }) => ({ label: path, checked: n.folderID?.toUpperCase() === f.id.toUpperCase(), action: () => onUpdateNotebook(n, { folderID: f.id }) })),
        ],
      },
    ];
    return <RowMenu id={`notebook-${n.id}`} items={items} />;
  };

  const folderMenu = (folderID) => {
    const folder = library.folders.find((f) => f.id === folderID);
    if (!folder) return null;
    const items = [
      { label: "Rename", action: () => setSheet({ kind: "renameFolder", folder }) },
      {
        label: "Color",
        items: [
          { label: "No Color", checked: !folder.inkKey, action: () => onUpdateFolder(folder, { inkKey: null }) },
          ...folderInks.map((ink) => ({ label: ink.title, dot: cssOf(ink), checked: folder.inkKey === ink.key, action: () => onUpdateFolder(folder, { inkKey: ink.key }) })),
        ],
      },
    ];
    return <RowMenu id={`folder-${folderID}`} items={items} />;
  };

  const inkCSS = (folderID) => {
    const key = inkForFolder(library, folderID);
    const ink = key ? colorNamed(key) : null;
    return ink ? cssOf(ink) : null;
  };

  const renderRow = (row) => {
    const common = { row, highlighted: highlight === row.id, keyboard, onChoose: () => choose(row) };
    switch (row.kind) {
      case "quickNotes": {
        const current = row.notebook.id === currentID;
        return <Row key={row.id} {...common} title={row.notebook.name} detail={current ? "open" : "always here"} icon="page" current={current} testID="switcher-quick-notes" />;
      }
      case "current": {
        const n = row.notebook;
        return (
          <Row key={row.id} {...common} title={n.name} detail="current book" icon={notebookIcon(n)} current={n.id === currentID}
            ink={inkCSS(n.folderID)} testID="switcher-current-book" label={`Current book, ${n.name}`} />
        );
      }
      case "notebook": {
        const n = row.notebook;
        return (
          <Row key={row.id} {...common} title={n.name} detail={notebookDetail(n, library, { place, query })} icon={notebookIcon(n)} current={n.id === currentID}
            ink={inkCSS(n.folderID)} menu={notebookMenu(n)} testID="switcher-notebook" label={n.name} />
        );
      }
      case "folder":
        return (
          <Row key={row.id} {...common} title={row.title} detail={countLabel(row.count)} icon="folder" chevron ink={row.folderID ? inkCSS(row.folderID) : null}
            menu={row.folderID ? folderMenu(row.folderID) : null} testID="switcher-folder" label={`Section ${row.title}, ${countLabel(row.count)}`} />
        );
      case "newNotebook":
        return <Row key={row.id} {...common} title={row.folderID ? `New notebook in ${folderPath(library.folders, row.folderID)}` : "New notebook"} icon="plus" testID="switcher-new-notebook" />;
      case "newNamed":
        return <Row key={row.id} {...common} title={`New notebook “${row.name}”`} icon="plus" testID="switcher-new-notebook" />;
      case "recentlyDeleted":
        return <Row key={row.id} {...common} title="Recently deleted" detail={countLabel(row.count)} icon="trash" chevron testID="switcher-recently-deleted" />;
      default:
        return null;
    }
  };

  const currentNotebook = library.notebooks.find((n) => n.id.toUpperCase() === currentID?.toUpperCase()) ?? null;
  const canShareWithPeople = !!sharing && !!currentNotebook && !currentNotebook.isQuickNote && !currentNotebook.sharedFrom;

  const sendPDF = async () => {
    if (!onExportPDF || preparing) return;
    setPreparing("pdf");
    try {
      await onExportPDF();
    } catch (err) {
      console.error("PDF export failed", { notebookID: currentID, err });
      showStatus(`PDF export failed: ${err.message}`);
    }
    setPreparing(null);
    setShareOpen(false);
  };

  // A PDF becomes a notebook; an .etch file is restored whole on the iPad for now.
  const importPicked = async (event) => {
    const file = event.target.files?.[0];
    event.target.value = "";
    if (!file) return;
    if (/\.etch$/i.test(file.name)) {
      showStatus("Open .etch files on the iPad for now");
      return;
    }
    if (!onImportPDF) {
      showStatus("Import isn't available here");
      return;
    }
    showStatus(`Importing ${file.name}`);
    try {
      await onImportPDF(file, { folderID: place.kind === "folder" ? place.folderID : null });
      onClose();
    } catch (err) {
      console.error("PDF import failed", { file: file.name, bytes: file.size, err });
      showStatus(`Couldn't import ${file.name}: ${err.message}`);
    }
  };

  const crumbTitle = placeTitle(place, library);

  return (
    <div className={`switcher ${phone ? "is-phone" : ""}`} onKeyDown={onKeyDown} data-testid="notebook-switcher">
      <GraphiteSheet seed="binder-index" tilt={-0.3} padding={[30, 22, 16, 22]} className="switcher-sheet">
        <div className="switcher-body">
          <div className="index-search">
            <GraphiteIcon name="search" size={24} ink="graphiteSoft" seed="index-search" className="index-search-icon" />
            <input
              ref={searchRef}
              className="index-search-field"
              value={query}
              placeholder="find a notebook"
              aria-label="find a notebook"
              autoCapitalize="none"
              autoCorrect="off"
              spellCheck={false}
              enterKeyHint="go"
              onChange={(e) => setQuery(e.target.value)}
              data-testid="switcher-search"
            />
            {query && (
              <button type="button" className="index-clear" aria-label="Clear search" onClick={() => setQuery("")}>clear</button>
            )}
            <SketchLine className="index-search-rule" from={[0, 0.5]} to={[1, 0.35]} seed="index-search-rule" lineWidth={1.2} ink="graphiteSoft" />
          </div>
          {!query && place.kind !== "front" && (
            <button type="button" className="index-crumb" aria-label="Back to all sections" onClick={() => setPlace({ kind: "front" })} data-testid="switcher-back">
              <GraphiteIcon name="back" size={22} ink="graphiteSoft" seed="index-back" />
              <span className="index-crumb-all">all</span>
              <span className="index-crumb-place">
                {crumbTitle}
                <SketchLine className="crumb-underline" from={[0.004, 0.5]} to={[0.96, 0.375]} seed={`crumb-${place.folderID ?? place.kind}`} ink="graphiteSoft" />
              </span>
            </button>
          )}
          <div className="index-list" style={{ maxHeight: maxListHeight }}>
            {groups.map((group) => (
              <div key={group.title ?? "untitled"} className="index-group">
                {group.title && (
                  <GroupHeading title={group.title} action={group.title === "Sections" && place.kind === "front" && !query
                    ? { label: "+ section", onClick: () => setSheet({ kind: "newFolder" }), testID: "switcher-new-folder" } : null} />
                )}
                {group.rows.map(renderRow)}
              </div>
            ))}
          </div>
          <div className="index-footer">
            <SketchLine className="index-footer-rule" seed="index-footer-rule" lineWidth={0.8} ink="faint" roughness={0.3} />
            <button type="button" className="footer-button" onClick={() => fileRef.current?.click()} data-testid="switcher-import" aria-description="PDF or Etch notebook">
              <GraphiteIcon name="importPage" size={22} ink="graphiteSoft" seed="footer-switcher-import" />
              <span>import</span>
            </button>
            <input ref={fileRef} type="file" accept="application/pdf,.pdf,.etch" hidden onChange={importPicked} data-testid="switcher-import-file" />
            <span className="share-anchor">
              <button type="button" className="footer-button" onClick={() => !preparing && setShareOpen(!shareOpen)} aria-expanded={shareOpen} data-testid="switcher-share">
                <GraphiteIcon name="share" size={22} ink="graphiteSoft" seed="footer-switcher-share" />
                <span>share</span>
              </button>
              {shareOpen && (
                <ShareMenu notebook={currentNotebook} canShareWithPeople={canShareWithPeople} preparing={preparing}
                  onClose={() => setShareOpen(false)}
                  onPeople={() => { setShareOpen(false); setSheet({ kind: "share", notebook: currentNotebook }); }}
                  onPDF={sendPDF}
                  onEtch={() => { setShareOpen(false); showStatus(".etch copies are made on the iPad for now"); }} />
              )}
            </span>
            <button type="button" className="footer-button" onClick={() => setSheet({ kind: "settings" })} data-testid="switcher-settings">
              <GraphiteIcon name="settings" size={22} ink="graphiteSoft" seed="footer-switcher-settings" />
              <span>settings</span>
            </button>
            <button type="button" className="footer-button" onClick={() => setSheet({ kind: "help" })} data-testid="switcher-help">
              <GraphiteIcon name="more" size={22} ink="graphiteSoft" seed="footer-switcher-help" />
              <span>help</span>
            </button>
            <span className="footer-space" />
            {keyboard && !phone && <FooterHint />}
          </div>
        </div>
      </GraphiteSheet>
      {sheet?.kind === "new" && (
        <NewNotebook library={library} folderID={sheet.folderID} initialName={sheet.name} onCancel={() => setSheet(null)}
          onCreate={async (spec) => { await onCreateNotebook(spec); setSheet(null); }} />
      )}
      {sheet?.kind === "newFolder" && (
        <NameEntry title="New Section" prompt="Section name, like MTX" onCancel={() => setSheet(null)}
          onSave={async (name) => { const folder = await onCreateFolder(name); setSheet(null); if (folder) stepInto(folder.id); }} />
      )}
      {sheet?.kind === "rename" && (
        <NameEntry title="Rename Notebook" prompt="Notebook name" initial={sheet.notebook.name} onCancel={() => setSheet(null)}
          onSave={async (name) => { await onUpdateNotebook(sheet.notebook, { name }); setSheet(null); }} />
      )}
      {sheet?.kind === "renameFolder" && (
        <NameEntry title="Rename Section" prompt="Section name" initial={sheet.folder.name} onCancel={() => setSheet(null)}
          onSave={async (name) => { await onUpdateFolder(sheet.folder, { name }); setSheet(null); }} />
      )}
      {sheet?.kind === "settings" && <Settings account={account} onSignOut={onSignOut} onCancel={() => setSheet(null)} />}
      {sheet?.kind === "share" && sharing && <SharePeople notebook={sheet.notebook} sharing={sharing} onCancel={() => setSheet(null)} />}
      {sheet?.kind === "help" && <Help onCancel={() => setSheet(null)} />}
    </div>
  );
}
