// Intro site behaviour: coming-soon message, scroll reveal and clip playback.
(function () {
  "use strict";

  var reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)").matches;

  // The App Store button shows a short "coming soon" message under it.
  document.querySelectorAll(".js-soon").forEach(function (button) {
    var target = document.getElementById(button.getAttribute("aria-describedby"));
    var timer;
    button.addEventListener("click", function () {
      if (!target) return;
      target.textContent = target.getAttribute("data-text");
      target.classList.add("show");
      clearTimeout(timer);
      timer = setTimeout(function () { target.classList.remove("show"); }, 4000);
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
    }, { rootMargin: "0px 0px -10% 0px" });
    reveals.forEach(function (el) { revealer.observe(el); });
  }

  // Play each screen recording only while it is on screen.
  // With reduced motion, show the controls and let the visitor start it.
  var clips = document.querySelectorAll(".js-clip");
  if (reduceMotion || !("IntersectionObserver" in window)) {
    clips.forEach(function (video) { video.controls = true; });
    return;
  }
  var player = new IntersectionObserver(function (entries) {
    entries.forEach(function (entry) {
      var video = entry.target;
      if (entry.isIntersecting) {
        video.preload = "auto";
        var playing = video.play();
        if (playing && playing.catch) {
          playing.catch(function () { video.controls = true; });
        }
      } else {
        video.pause();
      }
    });
  }, { threshold: 0.4 });
  clips.forEach(function (video) { player.observe(video); });
})();
