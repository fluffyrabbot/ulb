// How a star is known on GitHub's pages: given to a repository.
// reactionWatcher.js, loaded before this, does the watching.
//
// Two layouts are read, both seen signed in on 20 November 2026. A repository's page
// names the control `star-button`; it says "Star owner/name" with the outlined star,
// and "Unstar owner/name" with the filled one once the repository is starred. To a
// browser not signed in the same name is on a link to sign in, which is not a control.
// Lists of repositories, as the page of one's own stars is, hold two forms in a
// container, one to star and one to unstar, each posting to the repository's own
// address, and mark the container `on` while the repository is starred.
//
// A star given to a repository of Anthropic's and taken back, that day, was recorded
// and withdrawn.

(() => {
  const { collapsed, parseURL } = globalThis.universalLikeButtonCommon;

  const NAMED = "button[data-testid='star-button'], button[data-testid='unstar-button']";
  const FORMS = "form[action$='/star'], form[action$='/unstar']";
  const REPOSITORY = /^[A-Za-z0-9-]{1,39}\/[A-Za-z0-9._-]{1,100}$/;

  /** The repository a control is of, as `owner/name`, or null. */
  function repositoryOf(control) {
    // The earlier layout's forms post to the repository's address with what to do after it.
    const action = control.closest(FORMS)?.getAttribute("action");
    const actionPath = action ? parseURL(action, location.href)?.pathname ?? "" : "";
    const named = action
      ? /^\/([^/]+\/[^/]+)\/(?:un)?star$/.exec(actionPath)?.[1]
      : (document.querySelector("meta[name='octolytics-dimension-repository_nwo']")?.content ??
        location.pathname.split("/").slice(1, 3).join("/"));
    return REPOSITORY.test(named ?? "") ? named : null;
  }

  globalThis.watchExternalReactions({
    // The page changes the control over once GitHub has answered.
    settleDelay: 2000,
    gestures: [
      {
        externalReaction: "github-star",
        isControl: (element) =>
          element.matches(NAMED) || (element.matches("button") && Boolean(element.closest(".starring-container") && element.closest(FORMS))),
        isGiven(control) {
          const container = control.closest(".starring-container");
          if (container) return container.classList.contains("on");
          if (control.matches("[data-testid='unstar-button']")) return true;
          if (control.hasAttribute("aria-pressed")) return control.getAttribute("aria-pressed") === "true";
          if (control.querySelector(".octicon-star-fill")) return true;
          if (control.querySelector(".octicon-star")) return false;
          return null;
        },
      },
    ],
    subjectOf(control) {
      const repository = repositoryOf(control);
      if (!repository) return null;
      // A repository's own page is titled with what the repository is for. Signed in,
      // the page carries that in its title alone, with nothing about it for other sites.
      const ofPage = location.pathname.split("/").slice(1, 3).join("/").toLowerCase() === repository.toLowerCase();
      const described = collapsed(document.querySelector("meta[property='og:title']")?.content || document.title)
        .replace(/^GitHub - /, "")
        .replace(/ · GitHub$/, "");
      return {
        address: `https://github.com/${repository}`,
        title: ofPage && described.toLowerCase().startsWith(repository.toLowerCase()) ? described : repository,
      };
    },
  });
})();
