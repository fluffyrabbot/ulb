// How a star is known on GitHub's pages: given to a repository.
// reactionWatcher.js, loaded before this, does the watching.
//
// Two layouts are read. The earlier one holds two forms in a container, one to star
// and one to unstar, each posting to the repository's own address, and marks the
// container `on` while the repository is starred; lists of repositories are laid out
// so still. The one seen on a repository's page on 20 November 2026, by a browser not
// signed in, names the control `star-button`; there it was a link to sign in. Signed
// in, it is taken to be a button whose icon is the filled star once the repository is
// starred, which was not seen.

(() => {
  const { collapsed } = globalThis.externalReactionText;

  const NAMED = "button[data-testid='star-button'], button[data-testid='unstar-button']";
  const FORMS = "form[action$='/star'], form[action$='/unstar']";
  const REPOSITORY = /^[A-Za-z0-9-]{1,39}\/[A-Za-z0-9._-]{1,100}$/;

  /** The repository a control is of, as `owner/name`, or null. */
  function repositoryOf(control) {
    // The earlier layout's forms post to the repository's address with what to do after it.
    const action = control.closest(FORMS)?.getAttribute("action");
    const named = action
      ? /^\/([^/]+\/[^/]+)\/(?:un)?star$/.exec(new URL(action, location.href).pathname)?.[1]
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
      // A repository's own page is titled with what the repository is for.
      const ofPage = location.pathname.split("/").slice(1, 3).join("/").toLowerCase() === repository.toLowerCase();
      const described = collapsed(document.querySelector("meta[property='og:title']")?.content).replace(/^GitHub - /, "");
      return {
        address: `https://github.com/${repository}`,
        title: ofPage && described.toLowerCase().startsWith(repository.toLowerCase()) ? described : repository,
      };
    },
  });
})();
