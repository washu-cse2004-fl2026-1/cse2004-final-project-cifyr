import { useMemo, useState } from "react";
import { ownScope } from "../api.js";
import { countNotebooks, folderTree } from "../library.js";
import { Icon, Loop, SheetArt, Underline } from "./Sketch.jsx";

const pageCount = (doc) => doc.notebook.pages.filter((p) => !doc.deletedIDs?.[p.id.toUpperCase()]).length;

function meta(doc, extra) {
  const nb = doc.notebook;
  const parts = [];
  if (extra) parts.push(extra);
  if (nb.kind === "pdf") parts.push("pdf");
  if (nb.layoutMode === "canvas") parts.push("canvas");
  else {
    const n = pageCount(doc);
    parts.push(`${n} ${n === 1 ? "page" : "pages"}`);
  }
  return parts.join(" · ");
}

const iconFor = (doc) => (doc.notebook.layoutMode === "canvas" ? "canvas" : "sheet");

function Row({ icon, name, detail, onClick, seed, className = "", label }) {
  return (
    <li>
      <button type="button" className={`row ${className}`} onClick={onClick} aria-label={label}>
        <Icon name={icon} size={26} seed={seed} />
        <span className="row-name">{name}</span>
        {detail && <span className="row-meta">{detail}</span>}
        <Loop seed={seed} />
      </button>
    </li>
  );
}

function Section({ title, children }) {
  return (
    <section className="lib-section">
      <h2 className="lab">
        <span>{title}</span>
        <Underline seed={`lab:${title}`} />
      </h2>
      <ul className="rows">{children}</ul>
    </section>
  );
}

function NewNotebook({ onCreate, folderName }) {
  const [open, setOpen] = useState(false);
  const [name, setName] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState(null);

  if (!open) {
    return (
      <li>
        <button type="button" className="row row-new" onClick={() => setOpen(true)}>
          <Icon name="plus" size={24} />
          <span className="row-name">new notebook{folderName ? ` in ${folderName}` : ""}</span>
          <Loop seed="new" />
        </button>
      </li>
    );
  }
  const submit = async (event) => {
    event.preventDefault();
    setBusy(true);
    setError(null);
    try {
      await onCreate(name);
      setOpen(false);
      setName("");
    } catch (err) {
      console.error("create notebook failed", { name, err });
      setError(`Couldn't create "${name || "Untitled"}": ${err.message}`);
    } finally {
      setBusy(false);
    }
  };
  return (
    <li>
      <form className="new-form" onSubmit={submit}>
        <Icon name="plus" size={24} />
        <label className="visually-hidden" htmlFor="new-notebook-name">Notebook name</label>
        <input
          id="new-notebook-name"
          autoFocus
          value={name}
          maxLength={120}
          placeholder="name the notebook"
          onChange={(e) => setName(e.target.value)}
          onKeyDown={(e) => e.key === "Escape" && setOpen(false)}
          disabled={busy}
        />
        <button type="submit" className="ink-button" disabled={busy}>
          {busy ? "making…" : "make it"}
        </button>
        <Underline seed="new-form" className="new-underline" />
      </form>
      {error && <p className="error-note" role="alert">{error}</p>}
    </li>
  );
}

export default function Library({ library, account, onOpen, onCreate, onSignOut, onRetry }) {
  const [query, setQuery] = useState("");
  const [trail, setTrail] = useState([]);
  const tree = useMemo(() => folderTree(library.folders, library.notebooks), [library.folders, library.notebooks]);

  const nodeByID = useMemo(() => {
    const map = new Map();
    const walk = (nodes) => nodes.forEach((n) => { map.set(n.folder.id.toUpperCase(), n); walk(n.children); });
    walk(tree.roots);
    return map;
  }, [tree]);
  const here = trail.length ? nodeByID.get(trail[trail.length - 1]) : null;

  const open = (doc, scope = ownScope) => onOpen({ scope, notebookID: doc.notebook.id.toUpperCase() });
  const quickNotes = library.notebooks.filter((d) => d.notebook.isQuickNote);
  const recent = useMemo(() => {
    const stamp = (d) => Date.parse(d.notebook.lastOpenedAt ?? d.notebook.updatedAt ?? 0) || 0;
    return library.notebooks.filter((d) => !d.notebook.isQuickNote).sort((a, b) => stamp(b) - stamp(a)).slice(0, 3);
  }, [library.notebooks]);

  const found = useMemo(() => {
    const q = query.trim().toLowerCase();
    if (!q) return null;
    const own = library.notebooks.filter((d) => d.notebook.name.toLowerCase().includes(q)).map((doc) => ({ doc, scope: ownScope }));
    const shared = library.shared.filter((s) => s.doc?.notebook.name.toLowerCase().includes(q)).map((s) => ({ doc: s.doc, scope: s.scope, entry: s.entry }));
    return [...own, ...shared].slice(0, 12);
  }, [query, library.notebooks, library.shared]);

  const folderName = (id) => (id ? nodeByID.get(id.toUpperCase())?.folder.name : null);
  const stats = `${library.notebooks.length} ${library.notebooks.length === 1 ? "notebook" : "notebooks"} · ${library.folders.length} ${library.folders.length === 1 ? "folder" : "folders"}${library.shared.length ? ` · ${library.shared.length} shared` : ""}`;

  return (
    <main className="library">
      <header className="masthead">
        <h1 className="wordmark">
          Etch
          <Underline seed="wordmark" />
        </h1>
        <p className="masthead-lede">Your notebooks from the iPad, on this screen.</p>
        {library.status === "ready" && <p className="masthead-stats">{stats}</p>}
        <div className="account">
          <span className="account-email" title={account.userID}>{account.email ?? "signed in"}</span>
          <button type="button" className="text-button" onClick={onSignOut}>
            <Icon name="door" size={22} /> sign out
          </button>
        </div>
      </header>

      <div className="library-sheet sheet">
        <SheetArt seed="library" />
        <div className="sheet-in">
          <label className="search">
            <Icon name="search" size={26} />
            <span className="visually-hidden">Find a notebook</span>
            <input type="search" value={query} placeholder="find a notebook" onChange={(e) => setQuery(e.target.value)} />
            <Underline seed="search" className="search-line" />
          </label>

          {library.error && (
            <div className="error-note" role="alert">
              {library.error}
              {library.status === "error" && (
                <button type="button" className="text-button" onClick={onRetry}>try again</button>
              )}
            </div>
          )}

          {library.status === "loading" && <p className="quiet loading-note">Opening your library&hellip;</p>}

          {found && (
            <Section title={`${found.length ? "found" : "nothing found"}`}>
              {found.map(({ doc, scope, entry }) => (
                <Row key={`${scope.kind}:${doc.notebook.id}`} icon={iconFor(doc)} seed={doc.notebook.id} name={doc.notebook.name}
                  detail={meta(doc, entry ? `from ${entry.ownerEmail ?? "a friend"}` : folderName(doc.notebook.folderID))} onClick={() => open(doc, scope)} />
              ))}
              <NewNotebook onCreate={(name) => onCreate(name || query.trim())} />
            </Section>
          )}

          {!found && here && (
            <>
              <nav className="crumbs" aria-label="Folder">
                <button type="button" className="text-button" onClick={() => setTrail(trail.slice(0, -1))}>
                  <Icon name="back" size={22} /> {trail.length > 1 ? nodeByID.get(trail[trail.length - 2])?.folder.name : "library"}
                </button>
                <span className="crumb-here">{here.folder.name}</span>
              </nav>
              <ul className="rows">
                {here.children.map((node) => (
                  <Row key={node.folder.id} icon="folder" seed={node.folder.id} name={node.folder.name}
                    detail={`${countNotebooks(node)} ${countNotebooks(node) === 1 ? "notebook" : "notebooks"}`}
                    onClick={() => setTrail([...trail, node.folder.id.toUpperCase()])} />
                ))}
                {here.notebooks.map((doc) => (
                  <Row key={doc.notebook.id} icon={iconFor(doc)} seed={doc.notebook.id} name={doc.notebook.name} detail={meta(doc)} onClick={() => open(doc)} />
                ))}
                {here.children.length + here.notebooks.length === 0 && <li className="empty">An empty folder.</li>}
                <NewNotebook folderName={here.folder.name} onCreate={(name) => onCreate(name, here.folder.id)} />
              </ul>
            </>
          )}

          {!found && !here && library.status !== "loading" && (
            <>
              {quickNotes.length > 0 && (
                <ul className="rows">
                  {quickNotes.map((doc) => (
                    <Row key={doc.notebook.id} className="row-quick" icon="sheet" seed="quick" name="Quick Notes" detail={meta(doc)} onClick={() => open(doc)} />
                  ))}
                </ul>
              )}
              {recent.length > 0 && (
                <Section title="recent">
                  {recent.map((doc) => (
                    <Row key={doc.notebook.id} icon={iconFor(doc)} seed={doc.notebook.id} name={doc.notebook.name}
                      detail={meta(doc, folderName(doc.notebook.folderID))} onClick={() => open(doc)} />
                  ))}
                </Section>
              )}
              {tree.roots.length > 0 && (
                <Section title="folders">
                  {tree.roots.map((node) => (
                    <Row key={node.folder.id} icon="folder" seed={node.folder.id} name={node.folder.name}
                      detail={`${countNotebooks(node)} ${countNotebooks(node) === 1 ? "notebook" : "notebooks"}`}
                      onClick={() => setTrail([node.folder.id.toUpperCase()])} />
                  ))}
                </Section>
              )}
              <Section title="loose sheets">
                {tree.loose.filter((d) => !d.notebook.isQuickNote).map((doc) => (
                  <Row key={doc.notebook.id} icon={iconFor(doc)} seed={doc.notebook.id} name={doc.notebook.name} detail={meta(doc)} onClick={() => open(doc)} />
                ))}
                <NewNotebook onCreate={(name) => onCreate(name)} />
              </Section>
              {library.shared.length > 0 && (
                <Section title="shared with you">
                  {library.shared.map((s) => (
                    <Row key={`${s.scope.owner}/${s.scope.notebookID}`} icon="people" seed={s.scope.notebookID}
                      name={s.doc?.notebook.name ?? s.entry.name}
                      label={`${s.doc?.notebook.name ?? s.entry.name}, shared by ${s.entry.ownerEmail ?? "a friend"}${s.entry.role === "view" ? ", view only" : ""}`}
                      detail={s.error ? "couldn't open" : !s.doc ? "not synced yet" : `${s.entry.ownerEmail ?? "a friend"}${s.entry.role === "view" ? " · view only" : ""}`}
                      onClick={() => s.doc && open(s.doc, s.scope)} />
                  ))}
                </Section>
              )}
            </>
          )}
        </div>
      </div>
    </main>
  );
}
