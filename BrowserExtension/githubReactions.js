// SPDX-License-Identifier: MIT
// GitHub external-reaction adapter: watches repository stars on repository pages
// (`button[data-testid='star-button' | 'unstar-button']`) and repository lists
// (`.starring-container` forms), ignoring signed-out sign-in links.

(() => {
  const { collapsed, parseURL } = globalThis.universalLikeButtonCommon;

  const NAMED = "button[data-testid='star-button'], button[data-testid='unstar-button']";
  const FORMS = "form[action$='/star'], form[action$='/unstar']";
  const POST = `.starring-container, ${NAMED}`;
  const REPOSITORY = /^[A-Za-z0-9-]{1,39}\/[A-Za-z0-9._-]{1,100}$/;

  function isStarControl(element) {
    return (
      element.matches(NAMED) ||
      (element.matches("button") && Boolean(element.closest(".starring-container") && element.closest(FORMS)))
    );
  }

  /** The repository a control or container is of, as `owner/name`, or null. */
  function repositoryOf(scope) {
    // The earlier layout's forms post to the repository's address with what to do after it.
    const form = scope?.closest?.(FORMS) ?? scope?.querySelector?.(FORMS) ?? null;
    const action = form?.getAttribute("action");
    const actionPath = action ? parseURL(action, location.href)?.pathname ?? "" : "";
    const named = action
      ? /^\/([^/]+\/[^/]+)\/(?:un)?star$/.exec(actionPath)?.[1]
      : (document.querySelector("meta[name='octolytics-dimension-repository_nwo']")?.content ??
        location.pathname.split("/").slice(1, 3).join("/"));
    return REPOSITORY.test(named ?? "") ? named : null;
  }

  function repositoryAddress(repository) {
    return repository ? `https://github.com/${repository}` : null;
  }

  function extractPost(post) {
    const repository = repositoryOf(post);
    if (!repository) return null;
    // A repository's own page is titled with what the repository is for. Signed in,
    // the page carries that in its title alone, with nothing about it for other sites.
    const ofPage = location.pathname.split("/").slice(1, 3).join("/").toLowerCase() === repository.toLowerCase();
    const described = collapsed(document.querySelector("meta[property='og:title']")?.content || document.title)
      .replace(/^GitHub - /, "")
      .replace(/ · GitHub$/, "");
    return {
      address: repositoryAddress(repository),
      title: ofPage && described.toLowerCase().startsWith(repository.toLowerCase()) ? described : repository,
    };
  }

  const gestures = [
    {
      externalReaction: "github-star",
      isControl: isStarControl,
      controlIn(post) {
        if (!post) return null;
        if (isStarControl(post)) return post;
        const container = post.matches?.(".starring-container") ? post : post.querySelector?.(".starring-container");
        if (container) {
          return (
            container.querySelector(`${container.classList.contains("on") ? "form[action$='/unstar']" : "form[action$='/star']"} button`) ??
            container.querySelector("form[action$='/star'] button, form[action$='/unstar'] button")
          );
        }
        return post.querySelector?.(NAMED) ?? null;
      },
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
  ];

  (globalThis.universalLikeButtonSiteExtractors ??= {}).github = {
    identifier: "github",
    postSelector: POST,
    extractPost,
    gestures: Object.fromEntries(
      gestures.map((each) => [
        each.externalReaction,
        {
          controlIn: each.controlIn,
          isGivenIn(post) {
            const control = each.controlIn(post);
            return control ? each.isGiven(control) : null;
          },
        },
      ]),
    ),
  };

  globalThis.watchExternalReactions({
    identifier: "github",
    postSelector: POST,
    // The page changes the control over once GitHub has answered.
    settleDelay: 2000,
    gestures,
    subjectIdentityOf: (control) => ({ address: repositoryAddress(repositoryOf(control)) }),
    subjectOf: (control) => extractPost(control),
  });
})();
