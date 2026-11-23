// Public settings, built into the site so the GitHub Pages build needs no .env file; env vars still override them.
// The Google client ID is public: the browser's ID-token sign-in never uses a client secret.
const env = import.meta.env ?? {};

export const defaults = {
  baseURL: "https://etch-sync.bearhug-api.workers.dev",
  googleClientID: "897636185520-eg546nb6te5fsn31ekg8bb7n4mrbk3ea.apps.googleusercontent.com",
};

export const config = {
  baseURL: env.VITE_ETCH_API || defaults.baseURL,
  googleClientID: env.VITE_GOOGLE_CLIENT_ID || defaults.googleClientID,
};
