import { useCallback, useEffect, useMemo, useRef, useState, useSyncExternalStore } from "react";
import { createApi, ownScope } from "./api.js";
import { config } from "./config.js";
import { parseRoute, routeHash, routeKey as keyOf } from "./routes.js";
import Library from "./components/Library.jsx";
import NotebookView from "./components/NotebookView.jsx";
import SignIn from "./components/SignIn.jsx";
import { loadSession, needsRenewal, saveSession } from "./session.js";
import { LibrarySync, NotebookSession } from "./sync.js";

const pollInterval = 5000;


// The notebook a route names, as the library has it; null when it isn't there.
function findTarget(state, target) {
  if (target.scope.kind === "shared") {
    const shared = state.shared.find((s) => s.scope.owner === target.scope.owner && s.scope.notebookID === target.notebookID);
    if (!shared?.doc) return null;
    return { doc: shared.doc, readOnly: shared.entry.role === "view", sharedBy: shared.entry.ownerEmail ?? "a friend", folderName: null };
  }
  const doc = state.notebooks.find((d) => d.notebook.id.toUpperCase() === target.notebookID);
  if (!doc) return null;
  const folderID = doc.notebook.folderID?.toUpperCase();
  const folder = folderID ? state.folders.find((f) => f.id.toUpperCase() === folderID) : null;
  return { doc, readOnly: false, sharedBy: null, folderName: folder?.name ?? null };
}

function useHashRoute() {
  const [hash, setHash] = useState(() => (typeof location === "undefined" ? "" : location.hash));
  useEffect(() => {
    const onChange = () => setHash(location.hash);
    window.addEventListener("hashchange", onChange);
    return () => window.removeEventListener("hashchange", onChange);
  }, []);
  const go = useCallback((next) => {
    if (location.hash !== next) location.hash = next;
    setHash(next);
  }, []);
  return [hash, go];
}

export default function App({ apiFactory = createApi, settings = config }) {
  const [session, setSession] = useState(() => loadSession());
  const [signInError, setSignInError] = useState(null);
  const [signingIn, setSigningIn] = useState(false);

  const signOut = useCallback((reason) => {
    console.info("signing out", { reason: reason?.message ?? "asked to" });
    saveSession(null);
    setSession(null);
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

  if (!session) {
    return <SignIn clientID={settings.googleClientID} onCredential={onCredential} busy={signingIn} error={signInError} />;
  }
  return <SignedIn key={session.userID} api={api} account={session} onSignOut={() => signOut()} />;
}

function SignedIn({ api, account, onSignOut }) {
  const library = useMemo(() => new LibrarySync({ api, email: account.email }), [api, account.email]);
  const state = useSyncExternalStore(library.subscribe, library.getSnapshot);
  const [hash, go] = useHashRoute();
  const route = parseRoute(hash);
  const [open, setOpen] = useState(null);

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

  // The open notebook follows the route, once the library knows it.
  const routeKey = keyOf(route);
  const openRef = useRef(null);
  useEffect(() => {
    const target = parseRoute(hash);
    const key = keyOf(target);
    if (!target) {
      if (openRef.current) {
        openRef.current.session.close();
        openRef.current = null;
      }
      return;
    }
    if (state.status !== "ready" || openRef.current?.key === key) return;
    const found = findTarget(state, target);
    if (!found) return;
    const { doc, readOnly, sharedBy, folderName } = found;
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
    console.info("opened a notebook", { notebookID: target.notebookID, scope: target.scope.kind, readOnly });
    openRef.current?.session.close();
    openRef.current = { key, session, readOnly, sharedBy, folderName };
    setOpen(openRef.current);
  }, [hash, state, library, api]);

  useEffect(() => () => {
    const closing = openRef.current;
    openRef.current = null;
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

  // Unsaved strokes go before the tab is hidden or closed.
  useEffect(() => {
    if (!open) return undefined;
    const flush = () => open.session.flush().catch((err) => console.error("flush failed", { err }));
    const onHide = () => document.visibilityState === "hidden" && flush();
    document.addEventListener("visibilitychange", onHide);
    window.addEventListener("pagehide", flush);
    return () => {
      document.removeEventListener("visibilitychange", onHide);
      window.removeEventListener("pagehide", flush);
    };
  }, [open]);

  const onCreate = async (name, folderID) => {
    const doc = await library.createNotebook(name, { folderID });
    go(routeHash({ scope: ownScope, notebookID: doc.notebook.id }));
  };

  const missing = route && state.status === "ready" && !findTarget(state, route);
  if (route && open?.key === routeKey) {
    return (
      <NotebookView
        key={open.key}
        session={open.session}
        folderName={open.folderName}
        readOnly={open.readOnly}
        sharedBy={route.scope.kind === "shared" ? open.sharedBy : null}
        onBack={() => go("#/")}
      />
    );
  }
  return (
    <>
      {missing && (
        <p className="toast" role="alert">
          That notebook isn&rsquo;t in your library any more ({route.notebookID}).
        </p>
      )}
      <Library
        library={state}
        account={account}
        onOpen={(target) => go(routeHash(target))}
        onCreate={onCreate}
        onSignOut={onSignOut}
        onRetry={() => library.load().catch(() => {})}
      />
    </>
  );
}
