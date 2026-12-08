import { useCallback, useEffect, useMemo, useRef, useState, useSyncExternalStore } from "react";
import { createApi, ownScope } from "./api.js";
import { config } from "./config.js";
import { graphite } from "./graphite/palette.js";
import { toothedBackground } from "./graphite/texture.js";
import { setting } from "./editor/tools.js";
import { InkblotController, snapshotEditor } from "./graphite/inkblot.js";
import { parseRoute, routeHash, routeKey as keyOf } from "./routes.js";
import Editor from "./components/Editor.jsx";
import SignIn from "./components/SignIn.jsx";
import { findTarget, launchTarget, markOpened, quickNotesName, switcherLibrary } from "./launch.js";
import { loadSession, needsRenewal, saveSession } from "./session.js";
import { createDemoApi, demoAccount, demoMode } from "./demo/demoApi.js";
import { LibrarySync, NotebookSession } from "./sync.js";
import { LiveRoom, LiveWriting, liveURL, roomOwner } from "./live.js";

const pollInterval = 5000;

function useHashRoute() {
  const [hash, setHash] = useState(() => (typeof location === "undefined" ? "" : location.hash));
  useEffect(() => {
    const onChange = () => setHash(location.hash);
    window.addEventListener("hashchange", onChange);
    return () => window.removeEventListener("hashchange", onChange);
  }, []);
  const go = useCallback((next) => {
    // Replaced, never pushed: Safari's edge swipe goes back a page, and must not flip between notebooks.
    if (location.hash !== next) history.replaceState(null, "", next);
    setHash(next);
  }, []);
  return [hash, go];
}

export default function App({ apiFactory = createApi, settings = config, liveSocket = globalThis.WebSocket, demoFactory = createDemoApi }) {
  const [session, setSession] = useState(() => loadSession());
  const [demo, setDemo] = useState(() => demoMode.read());
  const [signInError, setSignInError] = useState(null);
  const [signingIn, setSigningIn] = useState(false);

  // Set by the signed-in app: saves (or, when the server refused the session, keeps in this browser) the open
  // notebook's unsaved ink before the token goes.
  const beforeSignOutRef = useRef(null);
  const signingOut = useRef(false);
  const signOut = useCallback(async (reason) => {
    if (signingOut.current) return;
    signingOut.current = true;
    console.info("signing out", { reason: reason?.message ?? "asked to" });
    try {
      await beforeSignOutRef.current?.({ refused: reason?.name === "SignedOutError" });
    } catch (err) {
      console.error("couldn't settle unsaved ink before signing out", { err });
    } finally {
      saveSession(null);
      setSession(null);
      demoMode.write(false);
      setDemo(false);
      history.replaceState(null, "", location.pathname + location.search);
      signingOut.current = false;
    }
    if (reason?.message) setSignInError(`You were signed out: ${reason.message}`);
  }, []);

  const api = useMemo(
    () => apiFactory({ baseURL: settings.baseURL, getToken: () => loadSession()?.token, onSignedOut: signOut }),
    [apiFactory, settings.baseURL, signOut],
  );

  const onCredential = useCallback(async (credential) => {
    setSigningIn(true);
    setSignInError(null);
    try {
      const result = await api.signInWithGoogle(credential);
      const next = { token: result.token, userID: result.userID, email: result.email ?? null };
      saveSession(next);
      setSession(next);
      console.info("signed in", { userID: next.userID });
    } catch (err) {
      console.error("sign-in failed", { err });
      setSignInError(`Couldn't sign in to Etch: ${err.message}`);
    } finally {
      setSigningIn(false);
    }
  }, [api]);

  // A session with under 30 days left is traded for a fresh one, once per load.
  useEffect(() => {
    if (!session || !needsRenewal(session)) return;
    api.renew()
      .then((result) => {
        const next = { token: result.token, userID: result.userID, email: result.email ?? session.email };
        saveSession(next);
        setSession(next);
        console.info("renewed the session", { userID: next.userID });
      })
      .catch((err) => console.error("session renewal failed; the current one still works", { err }));
  }, [api, session]);

  // Made only once the demo is opened, so a signed-in visit never touches the demo's storage.
  const demoApi = useMemo(() => (demo && !session ? demoFactory() : null), [demo, session, demoFactory]);
  const startDemo = useCallback(() => {
    console.info("opening the demo");
    history.replaceState(null, "", "#/");
    demoMode.write(true);
    setDemo(true);
  }, []);

  if (!session && demoApi) {
    return <SignedIn key="demo" api={demoApi} account={demoAccount} onSignOut={() => signOut()} beforeSignOutRef={beforeSignOutRef} liveSocket={liveSocket} />;
  }
  if (!session) {
    return <SignIn clientID={settings.googleClientID} onCredential={onCredential} onDemo={startDemo} busy={signingIn} error={signInError} />;
  }
  return <SignedIn key={session.userID} api={api} account={session} onSignOut={() => signOut()} beforeSignOutRef={beforeSignOutRef} liveSocket={liveSocket} />;
}

// LibraryUnreadableView, for a library the web couldn't read.
function Unreadable({ error, onRetry }) {
  return (
    <main className="unreadable" style={{ background: toothedBackground(graphite.shell) }}>
      <div className="unreadable-card">
        <h1>Your notebooks couldn&rsquo;t be opened</h1>
        <p>Nothing has been changed or saved over them. Try again, or reload Etch.</p>
        {error && <p className="unreadable-detail" role="alert">{error}</p>}
        <button type="button" className="bordered-button" onClick={onRetry}>Try again</button>
      </div>
    </main>
  );
}

function SignedIn({ api, account, onSignOut, beforeSignOutRef, liveSocket }) {
  const library = useMemo(() => new LibrarySync({ api, email: account.email }), [api, account.email]);
  const state = useSyncExternalStore(library.subscribe, library.getSnapshot);
  const [hash, go] = useHashRoute();
  const route = parseRoute(hash);
  const [open, setOpen] = useState(null);
  const makingQuickNotes = useRef(false);
  // The notebook switch's ink wash, kept across editors: the old one freezes its frame, the new one lets it go.
  const [inkblot] = useState(() => new InkblotController());

  useEffect(() => {
    library.load().catch(() => {});
  }, [library]);

  // Every 5 seconds while the tab is visible, and at once when it comes back.
  useEffect(() => {
    let timer = null;
    let stopped = false;
    const tick = async () => {
      if (stopped) return;
      if (document.visibilityState === "visible" && library.getSnapshot().status === "ready") {
        try {
          await library.poll();
        } catch (err) {
          console.error("polling stopped", { err });
        }
      }
      if (!stopped) timer = setTimeout(tick, pollInterval);
    };
    timer = setTimeout(tick, pollInterval);
    const onVisible = () => {
      if (document.visibilityState === "visible") {
        clearTimeout(timer);
        tick();
      }
    };
    document.addEventListener("visibilitychange", onVisible);
    return () => {
      stopped = true;
      clearTimeout(timer);
      document.removeEventListener("visibilitychange", onVisible);
    };
  }, [library]);

  // No home screen: with nothing named, open the last notebook, else Quick Notes, made the first time.
  useEffect(() => {
    if (route || state.status !== "ready") return;
    const target = launchTarget(state);
    if (target) {
      console.info("launching into a notebook", { notebookID: target.notebookID, scope: target.scope.kind });
      go(routeHash(target), { replace: true });
      return;
    }
    if (makingQuickNotes.current) return;
    makingQuickNotes.current = true;
    console.info("no Quick Notes yet; making it");
    library.createNotebook(quickNotesName, { paper: "dotted", isQuickNote: true })
      .then((doc) => go(routeHash({ scope: ownScope, notebookID: doc.notebook.id.toUpperCase() }), { replace: true }))
      .catch((err) => console.error("couldn't make Quick Notes", { err }));
  }, [route, state, library, go]);

  // The open notebook follows the route, once the library knows it.
  const routeKey = keyOf(route);
  const openRef = useRef(null);
  useEffect(() => {
    const target = parseRoute(hash);
    const key = keyOf(target);
    if (!target) return;
    if (state.status !== "ready" || openRef.current?.key === key) return;
    const found = findTarget(state, target);
    if (!found) return;
    const { doc, readOnly, sharedBy } = found;
    const stored = library.doc(target.scope, target.notebookID);
    const session = new NotebookSession({
      api,
      scope: target.scope,
      notebookID: target.notebookID,
      doc,
      docETag: stored?.etag ?? null,
      listing: library.listing(target.scope),
      readOnly,
    });
    // Every own notebook has a live room too, so this account's iPad, phone and browser write together. The demo
    // has no account to join one with.
    const owner = roomOwner(target.scope, account.userID);
    const live = account.demo ? null : new LiveWriting({
      room: new LiveRoom({
        url: liveURL(api.baseURL, owner, target.notebookID),
        getToken: () => loadSession()?.token,
        WebSocket: liveSocket,
        probe: () => (target.scope.kind === "shared" ? api.listFiles(target.scope) : api.version()),
      }),
      session,
      onSaved: () => (library.getSnapshot().status === "ready" ? library.poll() : null),
    });
    console.info("opened a notebook", { notebookID: target.notebookID, scope: target.scope.kind, readOnly, liveOwner: live ? owner : null });
    markOpened(key);
    openRef.current?.live?.stop();
    openRef.current?.session.close();
    openRef.current = { key, session, live, readOnly, sharedBy, target };
    live?.start();
    setOpen(openRef.current);
  }, [hash, state, library, api, account.userID, account.demo, liveSocket]);

  useEffect(() => () => {
    const closing = openRef.current;
    openRef.current = null;
    closing?.live?.stop();
    closing?.session.close();
  }, []);

  // Fresh listings reach the open notebook, which re-reads only what changed.
  useEffect(() => {
    if (!open) return undefined;
    const { session } = open;
    return library.onListing((scope, files) => {
      if (scope.kind === session.scope.kind && (scope.kind === "own" || scope.notebookID === session.scope.notebookID)) {
        session.applyListing(files).catch((err) => console.error("couldn't apply a listing", { err }));
      }
    });
  }, [library, open]);

  // Unsaved strokes go before the tab is hidden or closed, as keepalive requests that outlive the page; closing with
  // ink still unsaved asks first; coming back online retries what failed.
  useEffect(() => {
    if (!open) return undefined;
    const { session } = open;
    const flush = () => session.flush({ keepalive: true }).catch((err) => console.error("flush failed", { err }));
    const onHide = () => document.visibilityState === "hidden" && flush();
    const onLeave = (event) => {
      if (!session.hasUnsaved) return;
      flush();
      event.preventDefault();
      event.returnValue = "";
    };
    const onOnline = () => {
      console.info("back online; saving what's waiting");
      session.retryNow();
    };
    document.addEventListener("visibilitychange", onHide);
    window.addEventListener("pagehide", flush);
    window.addEventListener("beforeunload", onLeave);
    window.addEventListener("online", onOnline);
    return () => {
      document.removeEventListener("visibilitychange", onHide);
      window.removeEventListener("pagehide", flush);
      window.removeEventListener("beforeunload", onLeave);
      window.removeEventListener("online", onOnline);
    };
  }, [open]);

  useEffect(() => {
    beforeSignOutRef.current = async ({ refused }) => {
      const session = openRef.current?.session;
      if (!session) return;
      if (!refused) {
        try {
          await session.flush();
        } catch (err) {
          console.error("couldn't save before signing out", { err });
        }
      }
      session.stashUnsaved();
    };
    return () => {
      beforeSignOutRef.current = null;
    };
  }, [beforeSignOutRef]);

  const index = useMemo(() => switcherLibrary(state), [state, open?.key]); // eslint-disable-line react-hooks/exhaustive-deps

  const actions = useMemo(() => {
    // Switching notebooks runs the inkblot from the top-right corner, where the dog-ear is.
    const switchTo = (target) => {
      const hash = routeHash(target);
      if (location.hash === hash) return;
      inkblot.cover(snapshotEditor(document.querySelector(".editor")));
      go(hash);
    };
    return {
    openNotebook: (n) => switchTo(n.target),
    quickNotes: () => {
      const target = switcherLibrary(library.getSnapshot()).notebooks.find((n) => n.isQuickNote)?.target;
      if (target) switchTo(target);
    },
    createNotebook: async ({ name, folderID, layoutMode, paper }) => {
      const doc = await library.createNotebook(name, { folderID, layoutMode, paper });
      switchTo({ scope: ownScope, notebookID: doc.notebook.id.toUpperCase() });
    },
    createFolder: async (name) => {
      try {
        return await library.createFolder(name);
      } catch (err) {
        console.error("couldn't make a section", { name, err });
        return null;
      }
    },
    updateNotebook: (n, patch) => library.updateNotebook(n.id, patch).catch((err) => console.error("couldn't change a notebook", { id: n.id, patch, err })),
    updateFolder: (f, patch) => library.updateFolder(f.id, patch).catch((err) => console.error("couldn't change a section", { id: f.id, patch, err })),
    // A read PDF as a new notebook in a section (made first when it's new), then opened (finishPendingImport).
    importPDF: async ({ bytes, sizes, name, folderID = null, newFolderName = null }) => {
      let section = folderID;
      if (!section && newFolderName) section = (await library.createFolder(newFolderName)).id;
      const doc = await library.importPDF(bytes, { name, folderID: section, sizes });
      if (section) setting.write("lastImportFolder", section);
      switchTo({ scope: ownScope, notebookID: doc.notebook.id.toUpperCase() });
    },
    // A read PDF's pages after the last page of a notebook that isn't open, which then opens.
    appendPDF: async ({ bytes, sizes, notebookID }) => {
      await library.appendPDF(notebookID, bytes, { sizes });
      switchTo({ scope: ownScope, notebookID: notebookID.toUpperCase() });
    },
    sharing: account.demo ? null : {
      members: (notebookID) => api.members(notebookID),
      share: (notebookID, spec) => api.share(notebookID, spec),
      unshare: (notebookID, email) => api.unshare(notebookID, email),
    },
    };
  }, [library, go, inkblot, api, account.demo]);

  if (state.status === "error" && !open) return <Unreadable error={state.error} onRetry={() => library.load().catch(() => {})} />;

  const missing = route && state.status === "ready" && !findTarget(state, route);
  if (!open || open.key !== routeKey) {
    return (
      <main className="editor is-waiting" style={{ background: toothedBackground(graphite.shell) }} aria-busy="true">
        {missing && (
          <p className="toast" role="alert">
            That notebook isn&rsquo;t in your library any more ({route.notebookID}).{" "}
            <button type="button" className="text-button" onClick={() => go("#/")}>Open Quick Notes</button>
          </p>
        )}
      </main>
    );
  }
  const found = findTarget(state, open.target);
  return (
    <OpenNotebook
      key={open.key}
      open={open}
      found={found}
      index={index}
      account={account}
      actions={actions}
      inkblot={inkblot}
      onSignOut={onSignOut}
    />
  );
}

function OpenNotebook({ open, found, index, account, actions, inkblot, onSignOut }) {
  const notebook = found?.doc.notebook ?? open.session.getSnapshot().doc.notebook;
  return (
    <Editor
      session={open.session}
      liveWriting={open.live}
      notebookID={open.target.notebookID}
      title={notebook.name}
      section={found?.section ?? null}
      readOnly={open.readOnly}
      sharedBy={open.sharedBy}
      layoutMode={notebook.layoutMode ?? "pages"}
      library={index}
      account={account}
      onOpenNotebook={actions.openNotebook}
      onQuickNotes={actions.quickNotes}
      onCreateNotebook={actions.createNotebook}
      onCreateFolder={actions.createFolder}
      onUpdateNotebook={actions.updateNotebook}
      onUpdateFolder={actions.updateFolder}
      onImportPDF={actions.importPDF}
      onAppendPDF={actions.appendPDF}
      sharing={actions.sharing}
      onSignOut={onSignOut}
      inkblot={inkblot}
    />
  );
}
