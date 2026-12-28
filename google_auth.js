// Google sign-in for the web build: the Firebase pop-up runs here and the session is handed to the app's REST client.
(() => {
  let mods;
  const load = (v) => mods ??= Promise.all([
    import(`https://www.gstatic.com/firebasejs/${v}/firebase-app.js`),
    import(`https://www.gstatic.com/firebasejs/${v}/firebase-auth.js`),
  ]).catch((e) => { mods = undefined; throw e; });
  window.msGooglePreload = (v) => { load(v).catch(() => {}); };
  window.msGoogleSignIn = async (v, apiKey, projectId) => {
    try {
      const [{initializeApp}, A] = await load(v);
      const app = initializeApp({apiKey, authDomain: projectId + '.firebaseapp.com', projectId}, 'google-' + Date.now());
      const auth = A.initializeAuth(app, {persistence: A.inMemoryPersistence, popupRedirectResolver: A.browserPopupRedirectResolver});
      const u = (await A.signInWithPopup(auth, new A.GoogleAuthProvider())).user;
      return JSON.stringify({uid: u.uid, email: u.email || '', refreshToken: u.refreshToken});
    } catch (e) {
      return JSON.stringify({error: e.code || String(e)});
    }
  };
})();
