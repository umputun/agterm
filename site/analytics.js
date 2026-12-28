(() => {
  // GitHub Pages substitutes these public values during deployment.
  const token = "__POSTHOG_TOKEN__";
  const region = "__POSTHOG_REGION__";
  if (!token.startsWith("phc_") || navigator.doNotTrack === "1" || navigator.globalPrivacyControl) return;

  const sdk = document.createElement("script");
  sdk.src = `https://${region}-assets.i.posthog.com/static/array.js`;
  sdk.onload = () => {
    window.posthog?.init(token, {
      api_host: `https://${region}.i.posthog.com`,
      defaults: "2026-08-30",
      cookieless_mode: "always",
      person_profiles: "never",
      disable_session_recording: true,
      capture_pageview: true,
      autocapture: { dom_event_allowlist: ["click"], element_allowlist: ["a", "button", "summary"] },
      // Project settings can switch on more event types; privacy.html promises only these.
      before_send: (event) => (["$pageview", "$pageleave", "$autocapture"].includes(event?.event) ? event : null),
    });
  };
  document.head.appendChild(sdk);
})();
