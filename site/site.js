// Intro site behaviour: coming-soon message, scroll reveal and clip playback.
(function () {
  "use strict";

  var reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)").matches;

  // The App Store buttons show a short "coming soon" toast.
  var toast = document.querySelector(".toast");
  var toastTimer;
  document.querySelectorAll(".js-soon").forEach(function (button) {
    button.addEventListener("click", function () {
      if (!toast) return;
      // "|" marks where the message may break onto a second line on phones.
      toast.textContent = "";
      toast.getAttribute("data-text").split("|").forEach(function (part) {
        var span = document.createElement("span");
        span.textContent = part;
        toast.appendChild(span);
      });
      toast.classList.add("show");
      clearTimeout(toastTimer);
      toastTimer = setTimeout(function () { toast.classList.remove("show"); }, 3500);
    });
  });

  // Fade sections in as they scroll into view.
  var reveals = document.querySelectorAll(".reveal");
  if (!("IntersectionObserver" in window)) {
    reveals.forEach(function (el) { el.classList.add("in"); });
  } else {
    var revealer = new IntersectionObserver(function (entries) {
      entries.forEach(function (entry) {
        if (entry.isIntersecting) {
          entry.target.classList.add("in");
          revealer.unobserve(entry.target);
        }
      });
    }, { rootMargin: "0px 0px -6% 0px" });
    reveals.forEach(function (el) { revealer.observe(el); });
    // At the bottom of the page, show anything still waiting.
    window.addEventListener("scroll", function () {
      var root = document.documentElement;
      if (window.innerHeight + window.scrollY >= root.scrollHeight - 4) {
        reveals.forEach(function (el) { el.classList.add("in"); });
      }
    }, { passive: true });
  }

  // Screen recordings behave like silent animations with no controls.
  // - A clip starts only once most of it is on screen (90% of the clip, or
  //   60% of the viewport on short screens) and the page has settled for a
  //   moment, so a visitor scrolling past does not miss the opening.
  // - It pauses when it slips below that, and rewinds once fully off screen,
  //   so coming back always plays it from the start.
  // - The next clip loads while it is still about a screen away, so the
  //   first frame is ready when it arrives.
  // - A tap pauses or resumes a clip. Browsers that refuse to autoplay (for
  //   example iOS Low Power Mode) start the visible clips on the first tap.
  //   With reduced motion the clips wait for a tap instead.
  var clips = [].slice.call(document.querySelectorAll(".js-clip"));
  var SETTLE_MS = 250;
  var inView = new Set();
  var pausedByVisitor = new Set();
  var timers = new Map();

  function start(video) {
    video.preload = "auto";
    var playing = video.play();
    if (playing && playing.catch) playing.catch(function (err) {
      // Only a refusal means autoplay is blocked. A play() cut short by a
      // pause() while scrolling is not.
      if (err && err.name === "NotAllowedError") waitForTap();
    });
  }

  function cancel(video) {
    clearTimeout(timers.get(video));
    timers.delete(video);
  }

  // Start after a short pause, unless the visitor scrolls on in the meantime.
  function startSoon(video) {
    if (timers.has(video) || !video.paused) return;
    timers.set(video, setTimeout(function () {
      timers.delete(video);
      if (inView.has(video) && !pausedByVisitor.has(video)) start(video);
    }, SETTLE_MS));
  }

  var waiting = false;
  var resumedAt = 0;
  function waitForTap() {
    if (waiting) return;
    waiting = true;
    inView.forEach(function (video) { markHeld(video, true); });
    var resume = function (event) {
      if (event.target.closest(".clip-toggle")) return;
      waiting = false;
      resumedAt = Date.now();
      document.removeEventListener("touchend", resume, true);
      document.removeEventListener("click", resume, true);
      inView.forEach(function (video) {
        if (!reduceMotion && !pausedByVisitor.has(video)) start(video);
      });
    };
    document.addEventListener("touchend", resume, true);
    document.addEventListener("click", resume, true);
  }

  // Show the state on the phone frame: playing, or waiting for a tap.
  function frame(video) { return video.closest(".device"); }
  function markHeld(video, held) {
    var box = frame(video);
    if (box) box.classList.toggle("is-held", held);
  }
  function follow(video) {
    var box = frame(video);
    if (!box) return;
    video.addEventListener("playing", function () {
      box.classList.add("is-playing");
      markHeld(video, false);
    });
    video.addEventListener("pause", function () { box.classList.remove("is-playing"); });
  }

  clips.forEach(function (video) {
    video.controls = false;
    follow(video);
    if (reduceMotion) { pausedByVisitor.add(video); markHeld(video, true); }
    var button = frame(video).querySelector(".clip-toggle");
    function updateLabel() {
      button.setAttribute("aria-label", video.paused ? button.dataset.paused : button.dataset.playing);
      button.classList.toggle("playing", !video.paused);
    }
    video.addEventListener("play", updateLabel);
    video.addEventListener("pause", updateLabel);
    function toggle() {
      cancel(video);
      if (video.paused) {
        pausedByVisitor.delete(video);
        start(video);
      } else {
        pausedByVisitor.add(video);
        video.pause();
        markHeld(video, true);
      }
    }
    button.addEventListener("click", toggle);
    video.addEventListener("click", function () {
      if (Date.now() - resumedAt >= 800) toggle();
    });
  });

  if (!("IntersectionObserver" in window)) {
    if (!reduceMotion) clips.forEach(start);
    return;
  }

  function visibleEnough(entry) {
    var shown = entry.intersectionRect.height;
    return entry.intersectionRatio >= 0.9 || shown >= window.innerHeight * 0.6;
  }

  var player = new IntersectionObserver(function (entries) {
    entries.forEach(function (entry) {
      var video = entry.target;
      if (entry.isIntersecting && visibleEnough(entry)) {
        inView.add(video);
        if (!reduceMotion && !pausedByVisitor.has(video)) startSoon(video);
        return;
      }
      inView.delete(video);
      cancel(video);
      if (!video.paused) video.pause();
      if (!entry.isIntersecting) {
        // Fully off screen: rewind so the next visit starts from the top.
        if (video.currentTime > 0) video.currentTime = 0;
        if (reduceMotion) {
          pausedByVisitor.add(video);
          markHeld(video, true);
        } else {
          pausedByVisitor.delete(video);
          markHeld(video, false);
        }
      }
    });
  }, { threshold: [0, 0.25, 0.5, 0.6, 0.75, 0.9, 1] });

  // Load each clip while it is still about one screen away.
  var loader = new IntersectionObserver(function (entries) {
    entries.forEach(function (entry) {
      if (!entry.isIntersecting) return;
      entry.target.preload = "auto";
      loader.unobserve(entry.target);
    });
  }, { rootMargin: "100% 0px" });

  clips.forEach(function (video) {
    player.observe(video);
    loader.observe(video);
  });
})();
