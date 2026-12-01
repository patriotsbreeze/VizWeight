/* VizWeight site: hero dots, the phone checker and the how-it-works stage. No libraries.
   The pages work without this file. Everything it shows starts out `hidden`. */
(function () {
  "use strict";

  var SVGNS = "http://www.w3.org/2000/svg";

  /* ---------- 1. Hero dots ----------
     data-mounds holds one ellipse per food (or per piece of a curved food),
     measured on the final hero crop, in the overlay's 1000 x 1250 viewBox units:
     x, y = centre; rx, ry = half-axes; rot = turn in degrees; h = relative height.
     The dots only show the idea. They are not real sensor data. */
  function drawHeroDots() {
    var svg = document.querySelector("svg[data-mounds]");
    if (!svg) return;
    var mounds;
    try {
      mounds = JSON.parse(svg.getAttribute("data-mounds"));
    } catch (e) {
      return;
    }
    var layer = svg.querySelector(".hero-dots");
    if (!layer) return;

    var step = 25;
    for (var y = step; y < 1250; y += step) {
      for (var x = step; x < 1000; x += step) {
        var best = 0;
        for (var i = 0; i < mounds.length; i++) {
          var m = mounds[i];
          var t = (m.rot || 0) * Math.PI / 180;
          var dx = x - m.x;
          var dy = y - m.y;
          var u = (dx * Math.cos(t) + dy * Math.sin(t)) / m.rx;
          var v = (-dx * Math.sin(t) + dy * Math.cos(t)) / m.ry;
          var d = Math.sqrt(u * u + v * v);
          if (d < 1) {
            var r = 2.5 + 4.5 * m.h * (1 - d * d);
            if (r > best) best = r;
          }
        }
        if (best > 0) {
          var c = document.createElementNS(SVGNS, "circle");
          c.setAttribute("cx", x);
          c.setAttribute("cy", y);
          c.setAttribute("r", best.toFixed(2));
          c.setAttribute("class", "hero-dot");
          c.style.setProperty("--d", Math.round(y / 1250 * 1600) + "ms");
          layer.appendChild(c);
        }
      }
    }

    var reduce = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    if (!reduce) svg.classList.add("is-sweeping");

    var note = document.getElementById("hero-dots-note");
    if (note) note.hidden = false;
  }

  /* ---------- 2. Phone checker ----------
     Which iPhones have a LiDAR Scanner. Checked on 2026-11-29 against Apple's
     tech-spec pages. Sources:
       iPhone 18 Pro, 18 Pro Max (LiDAR Scanner listed): https://www.apple.com/iphone-18-pro/specs/
       iPhone 17 Pro, 17 Pro Max (LiDAR Scanner listed): https://support.apple.com/125091
       iPhone 17 (no LiDAR):  https://www.apple.com/iphone-17/specs/
       iPhone 17e (no LiDAR): https://www.apple.com/iphone-17e/specs/
       iPhone Air (no LiDAR): https://www.apple.com/iphone-air/specs/
       iPhone Duo (no LiDAR): https://www.apple.com/iphone-duo/specs/
       iPhone 16e (no LiDAR): https://www.apple.com/iphone-16e/specs/
       Line-up, no plain "iPhone 18" yet: https://www.apple.com/iphone/compare/
     iPhone 12 Pro through 18 Pro Max (Pro and Pro Max only) have LiDAR; no
     other iPhone does. Only verified models are listed. 1 = has LiDAR. */
  var PHONES = {
    "12": [["iPhone 12 mini", 0], ["iPhone 12", 0], ["iPhone 12 Pro", 1], ["iPhone 12 Pro Max", 1]],
    "13": [["iPhone 13 mini", 0], ["iPhone 13", 0], ["iPhone 13 Pro", 1], ["iPhone 13 Pro Max", 1]],
    "14": [["iPhone 14", 0], ["iPhone 14 Plus", 0], ["iPhone 14 Pro", 1], ["iPhone 14 Pro Max", 1]],
    "15": [["iPhone 15", 0], ["iPhone 15 Plus", 0], ["iPhone 15 Pro", 1], ["iPhone 15 Pro Max", 1]],
    "16": [["iPhone 16e", 0], ["iPhone 16", 0], ["iPhone 16 Plus", 0], ["iPhone 16 Pro", 1], ["iPhone 16 Pro Max", 1]],
    "17": [["iPhone 17e", 0], ["iPhone 17", 0], ["iPhone 17 Pro", 1], ["iPhone 17 Pro Max", 1]],
    "18": [["iPhone 18 Pro", 1], ["iPhone 18 Pro Max", 1]]
  };

  /* Chips in the first group that answer straight away. VizWeight needs iOS 17,
     which iPhone X, iPhone 8 and the first iPhone SE can't run, so those two
     chips (mayNotInstall) don't promise the app's own message. */
  var DIRECT = {
    "old": { result: "no", name: "iPhone 11 and older models", plural: true, mayNotInstall: true },
    "air": { result: "no", name: "iPhone Air" },
    "se": { result: "no", name: "iPhone SE", mayNotInstall: true },
    "duo": { result: "no", name: "iPhone Duo" },
    "unsure": { result: "unknown" }
  };

  var GLYPHS = {
    yes: ["M5 12.5l4.5 4.5L19 7.5"],
    no: ["M7 7l10 10M17 7L7 17"],
    unknown: ["M9.5 9.5a2.5 2.5 0 1 1 3.5 2.3c-.6.3-1 .8-1 1.5M12 17h.01"]
  };

  function glyph(kind) {
    var svg = document.createElementNS(SVGNS, "svg");
    svg.setAttribute("viewBox", "0 0 24 24");
    svg.setAttribute("width", "24");
    svg.setAttribute("height", "24");
    svg.setAttribute("aria-hidden", "true");
    svg.setAttribute("focusable", "false");
    if (kind === "unknown") {
      var circle = document.createElementNS(SVGNS, "circle");
      circle.setAttribute("cx", "12");
      circle.setAttribute("cy", "12");
      circle.setAttribute("r", "9");
      svg.appendChild(circle);
    }
    GLYPHS[kind].forEach(function (d) {
      var p = document.createElementNS(SVGNS, "path");
      p.setAttribute("d", d);
      svg.appendChild(p);
    });
    return svg;
  }

  function para(parts) {
    var p = document.createElement("p");
    parts.forEach(function (part) {
      if (typeof part === "string") {
        p.appendChild(document.createTextNode(part));
      } else {
        p.appendChild(part);
      }
    });
    return p;
  }

  function strong(text) {
    var b = document.createElement("strong");
    b.textContent = text;
    return b;
  }

  function link(text, href) {
    var a = document.createElement("a");
    a.href = href;
    a.textContent = text;
    return a;
  }

  function show(output, kind, paragraphs) {
    output.textContent = "";
    output.setAttribute("data-result", kind);
    if (kind) output.appendChild(glyph(kind));
    var body = document.createElement("div");
    paragraphs.forEach(function (p) { body.appendChild(p); });
    output.appendChild(body);
  }

  function yesResult(output, name) {
    show(output, "yes", [
      para([strong("Yes."), " The " + name + " has LiDAR, so VizWeight works on it. It also needs iOS 17 or newer. You can check under Settings, General, About, iOS Version."]),
      para([link("Next: find it in the App Store", "#store")])
    ]);
  }

  function noResult(output, name, plural, mayNotInstall) {
    var first = plural
      ? " " + name + " don't have LiDAR, so VizWeight can't measure food on them."
      : " The " + name + " doesn't have LiDAR, so VizWeight can't measure food on it.";
    var message = "\"This device can't scan food.\"";
    var second = mayNotInstall
      ? "If you can install VizWeight, the app will say " + message
      : "If you open the app on " + (plural ? "one of them" : "it") + ", the app will say " + message;
    show(output, "no", [
      para([strong("Not this phone."), first]),
      para([second])
    ]);
  }

  function unsureResult(output) {
    show(output, "unknown", [
      para(["Open Settings, tap General, then About. Model Name shows which iPhone you have. Then tap it above."])
    ]);
  }

  function promptResult(output, number) {
    output.textContent = "";
    output.removeAttribute("data-result");
    output.appendChild(para(["Now pick which iPhone " + number + "."]));
  }

  function chipLabel(name, number) {
    return name === "iPhone " + number ? name : name.replace(/^iPhone /, "");
  }

  function setUpChecker() {
    var form = document.getElementById("checker");
    if (!form) return;
    var groupA = form.querySelector("[data-group='a']");
    var groupB = form.querySelector("[data-group='b']");
    var legendB = groupB.querySelector("legend");
    var chipsB = groupB.querySelector(".chips");
    var output = form.querySelector(".checker-result");

    form.addEventListener("submit", function (e) { e.preventDefault(); });

    groupA.addEventListener("change", function (e) {
      var value = e.target.value;
      chipsB.textContent = "";
      if (PHONES[value]) {
        legendB.textContent = "Which iPhone " + value + "?";
        PHONES[value].forEach(function (model, i) {
          var label = document.createElement("label");
          label.className = "chip";
          var input = document.createElement("input");
          input.type = "radio";
          input.name = "model";
          input.value = String(i);
          var span = document.createElement("span");
          span.textContent = chipLabel(model[0], value);
          label.appendChild(input);
          label.appendChild(span);
          chipsB.appendChild(label);
        });
        groupB.setAttribute("data-number", value);
        groupB.hidden = false;
        promptResult(output, value);
        return;
      }
      groupB.hidden = true;
      var direct = DIRECT[value];
      if (!direct) return;
      if (direct.result === "unknown") unsureResult(output);
      else noResult(output, direct.name, direct.plural, direct.mayNotInstall);
    });

    groupB.addEventListener("change", function (e) {
      var number = groupB.getAttribute("data-number");
      var model = PHONES[number] && PHONES[number][Number(e.target.value)];
      if (!model) return;
      if (model[1]) yesResult(output, model[0]);
      else noResult(output, model[0], false);
    });

    form.hidden = false;
  }

  /* ---------- 3. Sticky stage for the how-it-works steps ----------
     From 1024px the CSS shows one sticky stage beside steps 1 to 4. This copies
     each step's picture into it and shows the one for the step in the middle of
     the screen. The copies are decoration: the stage is aria-hidden and inert,
     and each step keeps its own picture for screen readers. */
  function setUpStage() {
    var wrap = document.querySelector(".story-wrap");
    if (!wrap || !("IntersectionObserver" in window)) return;
    var steps = Array.prototype.slice.call(wrap.querySelectorAll(".story > li[data-step]"));
    if (!steps.length) return;

    var stage = document.createElement("div");
    stage.className = "stage";
    stage.setAttribute("aria-hidden", "true");
    stage.setAttribute("inert", "");
    var frame = document.createElement("div");
    frame.className = "stage-frame";
    var count = document.createElement("p");
    count.className = "stage-count";

    var items = {};
    steps.forEach(function (step) {
      var media = step.querySelector(".step-media");
      if (!media) return;
      var copy = media.cloneNode(true);
      copy.className = "stage-item";
      Array.prototype.forEach.call(copy.querySelectorAll("[id]"), function (el) { el.removeAttribute("id"); });
      Array.prototype.forEach.call(copy.querySelectorAll("[aria-labelledby]"), function (el) { el.removeAttribute("aria-labelledby"); });
      Array.prototype.forEach.call(copy.querySelectorAll("img"), function (img) { img.alt = ""; });
      Array.prototype.forEach.call(copy.querySelectorAll("a"), function (a) { a.tabIndex = -1; });
      frame.appendChild(copy);
      items[step.getAttribute("data-step")] = copy;
    });

    stage.appendChild(frame);
    stage.appendChild(count);
    wrap.appendChild(stage);
    document.documentElement.classList.add("has-stage");

    var current = null;
    function activate(n) {
      if (n === current) return;
      current = n;
      steps.forEach(function (step) {
        step.classList.toggle("is-active", step.getAttribute("data-step") === n);
      });
      Object.keys(items).forEach(function (key) {
        items[key].classList.toggle("is-active", key === n);
      });
      count.textContent = "Step " + n + " of " + steps.length;
    }
    activate(steps[0].getAttribute("data-step"));

    /* A step becomes active as it crosses the middle of the screen. */
    var io = new IntersectionObserver(function (entries) {
      entries.forEach(function (entry) {
        if (entry.isIntersecting) activate(entry.target.getAttribute("data-step"));
      });
    }, { rootMargin: "-45% 0px -45% 0px" });
    steps.forEach(function (step) { io.observe(step); });
  }

  /* Building the stage makes steps 1 to 4 taller. When the page opens on a
     link to a spot below them (like ./#get from the Help page), the browser's
     jump lands in the wrong place, so jump again once the layout is final. */
  function returnToHashTarget() {
    if (!location.hash || location.hash.length < 2) return;
    var target = document.getElementById(decodeURIComponent(location.hash.slice(1)));
    if (target) target.scrollIntoView({ behavior: "instant", block: "start" });
  }

  drawHeroDots();
  setUpChecker();
  setUpStage();
  returnToHashTarget();
})();
