import { useEffect, useRef, useState } from "react";
import { GraphiteSheet, SketchLine } from "../ui/graphite.jsx";
import { graphite } from "../graphite/palette.js";
import { toothedBackground } from "../graphite/texture.js";

const gisURL = "https://accounts.google.com/gsi/client";
let gisLoading = null;

// Google Identity Services, loaded once and only on the sign-in screen.
function loadGoogleIdentity() {
  if (globalThis.google?.accounts?.id) return Promise.resolve(globalThis.google);
  gisLoading ??= new Promise((resolve, reject) => {
    const script = document.createElement("script");
    script.src = gisURL;
    script.async = true;
    script.onload = () => resolve(globalThis.google);
    script.onerror = () => {
      gisLoading = null;
      reject(new Error(`Couldn't load Google sign-in from ${gisURL}`));
    };
    document.head.appendChild(script);
  });
  return gisLoading;
}

export default function SignIn({ clientID, onCredential, onDemo = null, busy = false, error = null }) {
  const buttonRef = useRef(null);
  const [loadError, setLoadError] = useState(null);

  useEffect(() => {
    if (!clientID) return undefined;
    let cancelled = false;
    loadGoogleIdentity()
      .then((google) => {
        if (cancelled || !buttonRef.current) return;
        google.accounts.id.initialize({
          client_id: clientID,
          callback: (response) => onCredential(response.credential),
          ux_mode: "popup",
        });
        google.accounts.id.renderButton(buttonRef.current, { theme: "outline", size: "large", shape: "pill", text: "signin_with", width: 260 });
        console.info("Google sign-in ready", { clientID });
      })
      .catch((err) => {
        console.error("Google sign-in didn't load", { err });
        if (!cancelled) setLoadError(err.message);
      });
    return () => {
      cancelled = true;
    };
  }, [clientID, onCredential]);

  return (
    <main className="signin" style={{ background: toothedBackground(graphite.shell) }}>
      <GraphiteSheet seed="signin" className="signin-card">
        <div className="signin-body">
          <h1 className="wordmark">
            Etch
            <SketchLine from={[0.004, 0.5]} to={[0.96, 0.375]} seed="signin-wordmark" lineWidth={1.4} />
          </h1>
          <p className="signin-lede">Your iPad notebooks, open on any screen. Write on a page here and it&rsquo;s on your iPad a moment later.</p>
          {clientID ? (
            <>
              <div className="google-button" ref={buttonRef} aria-busy={busy} />
              {busy && <p className="quiet">Signing in&hellip;</p>}
            </>
          ) : (
            <div className="setup-note" role="note">
              <h2>One step before signing in</h2>
              <p>
                This copy of Etch has no Google client ID yet. Create a <strong>Web application</strong> OAuth client in Google Cloud,
                add this site&rsquo;s origin to its authorized JavaScript origins, then set it as <code>VITE_GOOGLE_CLIENT_ID</code> in{" "}
                <code>cloud/web/.env.local</code> (see <code>.env.example</code>) and add it to the worker&rsquo;s <code>GOOGLE_CLIENT_IDS</code>.
              </p>
            </div>
          )}
          {(error || loadError) && (
            <p className="error-note" role="alert">
              {error || loadError}
            </p>
          )}
          <p className="quiet">Signs in with the same Google account as Etch on your iPad.</p>
          {onDemo && (
            <div className="signin-demo">
              <SketchLine className="signin-demo-rule" from={[0, 0.5]} to={[1, 0.5]} seed="signin-demo-rule" lineWidth={0.8} ink="faint" roughness={0.3} />
              <button type="button" className="bordered-button" onClick={onDemo} data-testid="signin-demo">Try it without signing in</button>
              <p className="quiet">No account. What you write stays in this browser.</p>
            </div>
          )}
          <p className="signin-links">
            <a href={`${import.meta.env.BASE_URL ?? "/"}privacy.html`}>privacy</a>
            <span aria-hidden="true"> · </span>
            <a href={`${import.meta.env.BASE_URL ?? "/"}terms.html`}>terms</a>
          </p>
        </div>
      </GraphiteSheet>
    </main>
  );
}
