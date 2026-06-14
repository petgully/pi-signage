/*
 * Pi Signage slideshow player.
 *
 * - Fetches the playlist from /api/manifest and rotates through it.
 * - Photos show for their configured duration; videos play to the end.
 * - Consecutive items crossfade between two stacked layers.
 * - The next image is preloaded so transitions are smooth.
 * - Polls the manifest; when the content "version" changes it swaps in the new
 *   playlist at the next item boundary (no jarring mid-item reload).
 */
(function () {
  "use strict";

  var body = document.body;
  var POLL_MS = Math.max(5, parseInt(body.dataset.poll || "15", 10)) * 1000;
  var TRANS_MS = Math.max(0, parseInt(body.dataset.transition || "1000", 10));
  var FIT = body.dataset.fit || "contain";
  var MUTED = body.dataset.muted === "1";

  var layers = Array.prototype.slice.call(document.querySelectorAll(".layer"));
  layers.forEach(function (l) {
    l.style.setProperty("--t", TRANS_MS + "ms");
  });
  var messageEl = document.getElementById("message");

  var playlist = [];
  var version = null;
  var pending = null; // {version, items} to apply at the next boundary
  var idx = -1;
  var activeSlot = 0;
  var advanceTimer = null;

  function showMessage(text) {
    messageEl.textContent = text;
    messageEl.classList.remove("hidden");
  }

  function hideMessage() {
    messageEl.classList.add("hidden");
  }

  function mediaUrl(file) {
    return "/media/" + encodeURIComponent(file);
  }

  function fetchManifest() {
    return fetch("/api/manifest", { cache: "no-store" })
      .then(function (r) { return r.ok ? r.json() : null; })
      .catch(function () { return null; });
  }

  function preload(item) {
    if (item && item.type === "image") {
      var im = new Image();
      im.src = mediaUrl(item.file);
    }
  }

  function clearLayer(layer) {
    var v = layer.querySelector("video");
    if (v) {
      try { v.pause(); } catch (e) { /* ignore */ }
      v.removeAttribute("src");
      try { v.load(); } catch (e) { /* ignore */ }
    }
    layer.innerHTML = "";
    layer.classList.remove("kenburns");
  }

  function buildImageLayer(layer, item) {
    var bg = document.createElement("div");
    bg.className = "bg";
    bg.style.backgroundImage = "url('" + mediaUrl(item.file) + "')";
    layer.appendChild(bg);

    var img = document.createElement("img");
    img.src = mediaUrl(item.file);
    img.alt = "";
    layer.appendChild(img);
    layer.classList.add("kenburns");
  }

  function buildVideoLayer(layer, item, onEnd) {
    var bg = document.createElement("div");
    bg.className = "bg";
    layer.appendChild(bg);

    var vid = document.createElement("video");
    vid.src = mediaUrl(item.file);
    vid.autoplay = true;
    vid.muted = MUTED;
    vid.playsInline = true;
    vid.controls = false;
    vid.preload = "auto";
    layer.appendChild(vid);

    var done = false;
    var go = function () {
      if (!done) { done = true; onEnd(); }
    };
    vid.addEventListener("ended", go, { once: true });
    vid.addEventListener("error", go, { once: true });
    // Safety net: if a video stalls, never get stuck forever.
    vid.addEventListener("loadedmetadata", function () {
      var capSec = (isFinite(vid.duration) && vid.duration > 0) ? vid.duration + 3 : 300;
      advanceTimer = setTimeout(go, capSec * 1000);
    }, { once: true });

    var p = vid.play();
    if (p && typeof p.catch === "function") {
      p.catch(function () { /* autoplay may be blocked; ended/cap will advance */ });
    }
  }

  function applyPending() {
    if (pending) {
      playlist = Array.isArray(pending.items) ? pending.items : [];
      version = pending.version;
      pending = null;
      idx = -1;
    }
  }

  function next() {
    if (advanceTimer) { clearTimeout(advanceTimer); advanceTimer = null; }
    applyPending();

    if (!playlist.length) {
      showMessage("No content to display");
      advanceTimer = setTimeout(next, 5000);
      return;
    }
    hideMessage();

    idx = (idx + 1) % playlist.length;
    var item = playlist[idx];

    var nextSlot = 1 - activeSlot;
    var layer = layers[nextSlot];
    clearLayer(layer);
    layer.classList.toggle("fit-cover", FIT === "cover");

    if (item.type === "video") {
      buildVideoLayer(layer, item, next);
    } else {
      buildImageLayer(layer, item);
      var durMs = Math.max(1, parseFloat(item.duration || 8)) * 1000;
      advanceTimer = setTimeout(next, durMs);
    }

    // Crossfade: reveal the new layer, hide the old one.
    layers[activeSlot].classList.remove("show");
    layer.classList.add("show");
    activeSlot = nextSlot;

    preload(playlist[(idx + 1) % playlist.length]);
  }

  function poll() {
    fetchManifest().then(function (m) {
      if (m && m.version !== version) {
        pending = m;
      }
      setTimeout(poll, POLL_MS);
    });
  }

  // Boot: grab the first manifest, start the loop, then poll for changes.
  showMessage("Loading signage\u2026");
  fetchManifest().then(function (m) {
    pending = m; // may be null on first failure; the loop retries
    next();
    setTimeout(poll, POLL_MS);
  });
})();
