// GitHub external-reaction adapter: watches repository stars on repository pages
// (`button[data-testid='star-button' | 'unstar-button']`) and repository lists
// (`.starring-container` forms), ignoring signed-out sign-in links.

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
