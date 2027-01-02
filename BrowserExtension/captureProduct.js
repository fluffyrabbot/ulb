// SPDX-License-Identifier: MIT
// Product identity, structured metadata, and live storefront offer resolution.

(() => {
  const {
    PRODUCT_FIELD_LIMITS,
    collapsed,
    isWebAddress,
    normalizeHost,
    parseURL,
    safeDecodeURIComponent,
    shortened,
    withoutQuery,
  } = globalThis.universalLikeButtonCommon;
  const { bestImageAddress, createElementMatcher, hostDetail, isSavableImageAddress, isVisibleElement } = globalThis.universalLikeButtonCaptureDOM;

  const { MAXIMUM_LIVE_ARTICLE_LENGTH } = globalThis.universalLikeButtonCaptureText;

  const UNIVERSAL_TRACKING_PARAMS = new Set([
    "fbclid", "gclid", "dclid", "msclkid", "mc_cid", "mc_eid", "srsltid",
  ]);
  const RETAIL_TRACKING_PARAMS = new Set([
    "ref", "ref_", "ref_src", "ref_url", "referrer",
    "_pos", "_sid", "_ss", "tag", "linkcode", "camp", "creative", "creativeasin",
    "psc", "qid", "sr", "sprefix", "crid", "dib", "dib_tag",
    "mkcid", "mkrid", "campid", "toolid", "customid", "click_key", "click_sum", "content-id",
  ]);
  const EBAY_HOST_PATTERN = /^(?:www\.|m\.)?ebay\.([a-z]{2,3}(?:\.[a-z]{2})?)$/;
  const LEADING_CURRENCY_SYMBOL_PATTERN = /^(?:(?:CA|US|NZ|HK|NT|A|S)\$|CHF(?:\s|\d)|[$€£¥₩₹])/i;
  const STRIP_CURRENCY_PREFIX_PATTERN = /^(?:(?:CA|US|NZ|HK|NT|A|S)\$|CHF(?=\s|\d)|[$€£¥₩₹])\s*/i;

  const PRODUCT_CURRENCY_SYMBOLS = {
    USD: "$",
    EUR: "€",
    GBP: "£",
    JPY: "¥",
    CAD: "CA$",
    AUD: "A$",
    CHF: "CHF ",
    KRW: "₩",
    INR: "₹",
  };

  /** Canonicalizes Amazon, Etsy, eBay, Shopify, and tracking-laden store product URLs while keeping variant parameters. */
  function canonicalizeProductURL(rawURL, stripFragment = false) {
    const url = parseURL(rawURL, document.baseURI);
    if (!url) return null;
    const host = normalizeHost(url.hostname) ?? "";

    const amazonMatch = /^(?:www\.|m\.|smile\.)?amazon\.([a-z]{2,3}(?:\.[a-z]{2})?)$/.exec(host);
    if (amazonMatch) {
      const asinMatch = /(?:\/dp\/|\/gp\/product\/|\/gp\/aw\/d\/|\/d\/[^/]+\/)([A-Z0-9]{10})(?:\/|$)/i.exec(url.pathname);
      if (asinMatch) {
        return `https://www.amazon.${amazonMatch[1]}/dp/${asinMatch[1].toUpperCase()}`;
      }
    }

    if (/^(?:www\.|m\.)?etsy\.com$/.test(host)) {
      const etsyMatch = /^\/(?:[a-z]{2}(?:-[a-z]{2})?\/)?listing\/(\d+)(?:\/|$)/i.exec(url.pathname);
      if (etsyMatch) {
        return `https://www.etsy.com/listing/${etsyMatch[1]}`;
      }
    }

    const ebayMatch = EBAY_HOST_PATTERN.exec(host);
    if (ebayMatch) {
      const ebayItem = /^\/itm\/(?:[^/]+\/)?(\d+)(?:\/|$)/i.exec(url.pathname);
      if (ebayItem) {
        const canonical = new URL(`https://www.ebay.${ebayMatch[1]}/itm/${ebayItem[1]}`);
        // Retailer-variation rule (shared with Swift ProductURLCanonicalizer):
        // case-insensitive `var` name, keep `+` literal (RFC 3986 percent-decoding),
        // trim whitespace/BOM, strictly ASCII [A-Za-z0-9_-]{1,32}, skip invalid values,
        // and keep the first valid value once as `?var=<value>`.
        const rawSearch = url.search.startsWith("?") ? url.search.slice(1) : "";
        for (const pair of rawSearch.split("&")) {
          if (!pair) continue;
          const eqIndex = pair.indexOf("=");
          if (eqIndex < 0) continue;
          const key = safeDecodeURIComponent(pair.slice(0, eqIndex));
          if (key.toLowerCase() !== "var") continue;
          const rawVar = safeDecodeURIComponent(pair.slice(eqIndex + 1));
          const trimmed = rawVar.trim();
          if (/^[A-Za-z0-9_-]{1,32}$/.test(trimmed)) {
            canonical.searchParams.set("var", trimmed);
            break;
          }
        }
        return canonical.href;
      }
    }

    const shopifyPattern = /^(\/(?:[a-z]{2}(?:-[a-z]{2})?\/)?)collections\/[^/]+\/(products\/[^/]+)\/?$/i;
    const isShopifyCollectionProduct = shopifyPattern.test(url.pathname);
    const isProductPath = isShopifyCollectionProduct
      || /^\/(?:[a-z]{2}(?:-[a-z]{2})?\/)?products\/[^/]+\/?$/i.test(url.pathname);
    if (isShopifyCollectionProduct) {
      url.pathname = url.pathname.replace(shopifyPattern, "$1$2");
    }
    const isTrackingParam = (key) => {
      const lower = key.toLowerCase();
      return UNIVERSAL_TRACKING_PARAMS.has(lower)
        || /^(?:utm_|ga_)/.test(lower)
        || (isProductPath && (RETAIL_TRACKING_PARAMS.has(lower) || /^(?:pd_rd_|pf_rd_|pr_)/.test(lower)));
    };
    for (const key of [...url.searchParams.keys()]) {
      if (isTrackingParam(key)) {
        url.searchParams.delete(key);
      }
    }
    const isHashRoute = url.hash.startsWith("#/") || url.hash.startsWith("#!/");
    if (isHashRoute) {
      const rawFragment = url.hash.slice(1);
      const qIndex = rawFragment.indexOf("?");
      if (qIndex >= 0) {
        const routePath = rawFragment.slice(0, qIndex);
        const routeQuery = rawFragment.slice(qIndex + 1);
        const keptPairs = [];
        for (const pair of routeQuery.split("&")) {
          if (!pair) continue;
          const eqIndex = pair.indexOf("=");
          const rawKey = eqIndex >= 0 ? pair.slice(0, eqIndex) : pair;
          if (!isTrackingParam(safeDecodeURIComponent(rawKey))) {
            keptPairs.push(pair);
          }
        }
        url.hash = keptPairs.length > 0 ? `${routePath}?${keptPairs.join("&")}` : routePath;
      }
    } else if (isShopifyCollectionProduct || stripFragment) {
      url.hash = "";
    }
    return isWebAddress(url.href) ? url.href : null;
  }

  /** Formats a product price or price range with ISO 4217 symbol normalization. */
  function formatProductPrice(rawPrice, rawCurrency, rawHighPrice) {
    const code = typeof rawCurrency === "string" ? collapsed(rawCurrency).toUpperCase() : "";
    const formatOne = (value) => {
      if (value === null || value === undefined) return "";
      const raw = typeof value === "number"
        ? (Number.isFinite(value) ? String(value) : "")
        : (typeof value === "string" ? collapsed(value) : "");
      if (!raw) return "";
      const hasLeadingSymbol = LEADING_CURRENCY_SYMBOL_PATTERN.test(raw);
      if (hasLeadingSymbol) {
        if (!code) return raw;
        const expected = PRODUCT_CURRENCY_SYMBOLS[code];
        if (expected && raw.toUpperCase().startsWith(expected.trim().toUpperCase())) return raw;
      }
      const stripped = raw.replace(STRIP_CURRENCY_PREFIX_PATTERN, "").replace(/\s+/g, "");
      const amountMatch = /^(\d[\d,]*(?:\.\d+)?)$/.exec(stripped);
      if (!amountMatch) return raw;
      const amount = amountMatch[1];
      if (!code) return hasLeadingSymbol ? raw : amount;
      const symbol = PRODUCT_CURRENCY_SYMBOLS[code];
      if (symbol) return `${symbol}${amount}`;
      return /^[A-Z]{3}$/.test(code) ? `${amount} ${code}` : amount;
    };

    const low = formatOne(rawPrice);
    if (!low) return "";
    if (hasUsablePriceValue(rawHighPrice)) {
      const high = formatOne(rawHighPrice);
      if (high && high !== low) return `${low}–${high}`;
    }
    return low;
  }

  function isAllowedPageProductURL(candidateURL, pageURL) {
    const candidate = parseURL(candidateURL, document.baseURI);
    const page = parseURL(pageURL);
    if (!candidate || !page || !isWebAddress(candidate.href) || !isWebAddress(page.href)) return false;
    if (page.protocol === "https:" && candidate.protocol !== "https:") return false;
    return candidate.origin === page.origin;
  }

  const SCHEMA_PAGE_TYPES = new Set(["webpage", "itempage"]);
  const SCHEMA_PRODUCT_TYPES = new Set(["product", "individualproduct", "productmodel"]);

  function normalizedSchemaTypes(rawType) {
    if (rawType === undefined) return { names: [], malformed: false };
    const list = Array.isArray(rawType) ? rawType : [rawType];
    const names = [];
    for (const entry of list) {
      if (typeof entry !== "string") return { names: [], malformed: true };
      const cleaned = collapsed(entry).replace(/^https?:\/\/schema\.org\//i, "").toLowerCase();
      if (!cleaned) return { names: [], malformed: true };
      names.push(cleaned);
    }
    return { names, malformed: names.length === 0 };
  }

  function isForbiddenServiceType(names) {
    return names.some((name) => name === "service" || name.endsWith("service"));
  }

  function isProductSchemaType(rawType) {
    const { names, malformed } = normalizedSchemaTypes(rawType);
    if (malformed || names.length === 0 || isForbiddenServiceType(names)) return false;
    return names.some((name) => SCHEMA_PRODUCT_TYPES.has(name));
  }

  function isProductGroupSchemaType(rawType) {
    const { names, malformed } = normalizedSchemaTypes(rawType);
    if (malformed || names.length === 0 || isForbiddenServiceType(names)) return false;
    return names.includes("productgroup");
  }

  function isValidOfferNodeType(rawType) {
    if (rawType === undefined) return true;
    const { names, malformed } = normalizedSchemaTypes(rawType);
    if (malformed || names.length === 0 || isForbiddenServiceType(names)) return false;
    return names.some((name) => name === "offer" || name === "aggregateoffer");
  }

  function isPageSchemaType(rawType) {
    const { names, malformed } = normalizedSchemaTypes(rawType);
    if (malformed || names.length === 0) return false;
    return names.some((name) => SCHEMA_PAGE_TYPES.has(name));
  }

  function isItemListSchemaType(rawType) {
    const { names, malformed } = normalizedSchemaTypes(rawType);
    if (malformed || names.length === 0) return false;
    return names.includes("itemlist");
  }

  function extractProductImageValue(value) {
    if (!value) return null;
    if (typeof value === "string") {
      const resolved = parseURL(value, document.baseURI)?.href ?? null;
      return resolved && isSavableImageAddress(resolved) ? resolved : null;
    }
    if (Array.isArray(value)) {
      for (const entry of value.slice(0, 8)) {
        const resolved = extractProductImageValue(entry);
        if (resolved) return resolved;
      }
      return null;
    }
    if (typeof value === "object") {
      return extractProductImageValue(value.url ?? value.contentUrl ?? value.thumbnailUrl ?? value["@id"]);
    }
    return null;
  }

  function extractBrandName(brand) {
    if (!brand) return "";
    if (typeof brand === "string") return collapsed(brand);
    if (Array.isArray(brand)) {
      for (const entry of brand) {
        const name = extractBrandName(entry);
        if (name) return name;
      }
      return "";
    }
    if (typeof brand === "object") {
      return collapsed(brand.name ?? brand.title ?? brand.legalName);
    }
    return "";
  }

  function availabilityTextOf(raw) {
    if (typeof raw === "string") return raw;
    if (raw && typeof raw === "object" && typeof raw["@id"] === "string") return raw["@id"];
    return "";
  }

  function humanizeAvailability(raw) {
    const text = collapsed(availabilityTextOf(raw)).replace(/^https?:\/\/schema\.org\//i, "");
    if (!text) return "";
    const mapped = {
      InStock: "In stock",
      OutOfStock: "Out of stock",
      PreOrder: "Pre-order",
      PreSale: "Pre-sale",
      LimitedAvailability: "Limited availability",
      BackOrder: "Backorder",
      SoldOut: "Sold out",
      OnlineOnly: "Online only",
      InStoreOnly: "In store only",
      Discontinued: "Discontinued",
    };
    return mapped[text] ?? text;
  }

  function cleanProductDescription(raw) {
    if (typeof raw !== "string") return "";
    return collapsed(raw.replace(/<[^>]{0,200}>/g, " "));
  }

  const VARIANT_QUERY_PARAMS = ["variant", "var"];
  const LISTING_IDENTITY_QUERY_PARAMS = new Set([
    "id",
    "item",
    "itemid",
    "item_id",
    "product",
    "productid",
    "product_id",
    "pid",
    "p",
    "sku",
    "asin",
    "slug",
    "listing",
    "listing_id",
    "listingid",
    "goods_id",
    "goodsid",
    "prod_id",
    "prodid",
    "article_id",
    "articleid",
  ]);

  function hashRouteOf(parsedURL) {
    const hash = parsedURL?.hash ?? "";
    return hash.startsWith("#/") || hash.startsWith("#!/") ? hash : "";
  }

  function variantEntriesOf(parsedURL) {
    const entries = [];
    if (!parsedURL) return entries;
    for (const [key, value] of parsedURL.searchParams.entries()) {
      const lower = key.toLowerCase();
      if (VARIANT_QUERY_PARAMS.includes(lower) && value) {
        entries.push([key, lower, value]);
      }
    }
    return entries;
  }

  const parsedURLParamCache = new WeakMap();
  const EMPTY_ANALYZED_PARAMS = Object.freeze({
    variants: new Map(),
    nonVariantsSorted: new Map(),
    nonVariantsOrdered: new Map(),
    nonVariantsExact: new Map(),
  });

  function analyzeProductURLParams(parsedURL) {
    if (!parsedURL || !parsedURL.search) return EMPTY_ANALYZED_PARAMS;
    const cached = parsedURLParamCache.get(parsedURL);
    if (cached) return cached;
    const variants = new Map();
    const nonVariantsOrdered = new Map();
    const nonVariantsExact = new Map();
    const pushTo = (map, key, value) => {
      let values = map.get(key);
      if (!values) {
        values = [];
        map.set(key, values);
      }
      values.push(value);
    };
    for (const [key, value] of parsedURL.searchParams.entries()) {
      const lower = key.toLowerCase();
      if (VARIANT_QUERY_PARAMS.includes(lower)) {
        if (value) pushTo(variants, lower, value);
      } else {
        pushTo(nonVariantsOrdered, lower, value);
        pushTo(nonVariantsExact, key, value);
      }
    }
    const nonVariantsSorted = new Map();
    for (const [key, values] of nonVariantsOrdered.entries()) {
      nonVariantsSorted.set(key, values.length > 1 ? [...values].sort() : values);
    }
    const analyzed = { variants, nonVariantsSorted, nonVariantsOrdered, nonVariantsExact };
    parsedURLParamCache.set(parsedURL, analyzed);
    return analyzed;
  }

  function sameValueList(first, second) {
    if (!first || !second || first.length !== second.length) return false;
    for (let index = 0; index < first.length; index += 1) {
      if (first[index] !== second[index]) return false;
    }
    return true;
  }

  function classifyProductURLRelation(rawCandidateURL, referenceCanonicalURL) {
    if (typeof rawCandidateURL !== "string" || !referenceCanonicalURL) return null;
    const candidateCanonical = canonicalizeProductURL(rawCandidateURL);
    const candidateParsed = candidateCanonical ? parseURL(candidateCanonical) : parseURL(rawCandidateURL, document.baseURI);
    const referenceCanonical = canonicalizeProductURL(referenceCanonicalURL) ?? referenceCanonicalURL;
    const referenceParsed = parseURL(referenceCanonical);
    return classifyParsedProductURLRelation(candidateParsed, referenceParsed, candidateCanonical);
  }

  function classifyParsedProductURLRelation(candidateParsed, referenceParsed, candidateCanonical = null) {
    if (!candidateParsed || !referenceParsed) return null;

    const sameOrigin = candidateParsed.origin === referenceParsed.origin;
    const samePath = sameOrigin && candidateParsed.pathname === referenceParsed.pathname;

    const cHash = hashRouteOf(candidateParsed);
    const rHash = hashRouteOf(referenceParsed);
    let hashRelation = "same";
    if (cHash !== rHash) {
      if ((cHash && rHash) || (!rHash && cHash)) {
        hashRelation = "conflict";
      } else {
        hashRelation = (referenceParsed.pathname === "/" || referenceParsed.pathname === "")
          ? "candidate_omits_root_hash"
          : "candidate_omits_subpath_hash";
      }
    }

    if (!candidateParsed.search && !referenceParsed.search) {
      return {
        sameOrigin,
        samePath,
        hashRelation,
        queryConflict: false,
        identityKeyMismatch: false,
        variantRelation: "unspecified",
        candidateCanonical: candidateCanonical ?? candidateParsed.href,
      };
    }

    const cParams = analyzeProductURLParams(candidateParsed);
    const rParams = analyzeProductURLParams(referenceParsed);
    const candidateNonVariants = cParams.nonVariantsSorted;
    const referenceNonVariants = rParams.nonVariantsSorted;
    const candidateOrderedNonVariants = cParams.nonVariantsOrdered;
    const referenceOrderedNonVariants = rParams.nonVariantsOrdered;
    const candidateExactNonVariants = cParams.nonVariantsExact;
    const referenceExactNonVariants = rParams.nonVariantsExact;
    let queryConflict = false;
    let identityKeyMismatch = false;
    for (const [key, values] of candidateNonVariants.entries()) {
      if (referenceNonVariants.has(key)) {
        if (!sameValueList(values, referenceNonVariants.get(key))) {
          queryConflict = true;
        }
      } else if (samePath && LISTING_IDENTITY_QUERY_PARAMS.has(key)) {
        identityKeyMismatch = true;
      }
    }
    if (!queryConflict) {
      for (const lowerKey of candidateNonVariants.keys()) {
        if (!LISTING_IDENTITY_QUERY_PARAMS.has(lowerKey) || !referenceNonVariants.has(lowerKey)) continue;
        let candidateExactCount = 0;
        let referenceExactCount = 0;
        let hasSharedExactKey = false;
        let exactKeysMatch = true;
        for (const [exactKey, exactValues] of candidateExactNonVariants.entries()) {
          if (exactKey.toLowerCase() !== lowerKey) continue;
          candidateExactCount += 1;
          if (referenceExactNonVariants.has(exactKey)) {
            hasSharedExactKey = true;
            if (!sameValueList(exactValues, referenceExactNonVariants.get(exactKey))) {
              exactKeysMatch = false;
            }
          } else {
            exactKeysMatch = false;
          }
        }
        for (const exactKey of referenceExactNonVariants.keys()) {
          if (exactKey.toLowerCase() !== lowerKey) continue;
          referenceExactCount += 1;
          if (!candidateExactNonVariants.has(exactKey)) {
            exactKeysMatch = false;
          }
        }
        if (!exactKeysMatch) {
          if (
            hasSharedExactKey ||
            candidateExactCount !== referenceExactCount ||
            !sameValueList(candidateOrderedNonVariants.get(lowerKey), referenceOrderedNonVariants.get(lowerKey))
          ) {
            queryConflict = true;
            break;
          }
        }
      }
    }
    if (samePath && !identityKeyMismatch) {
      for (const key of referenceNonVariants.keys()) {
        if (!candidateNonVariants.has(key) && LISTING_IDENTITY_QUERY_PARAMS.has(key)) {
          identityKeyMismatch = true;
          break;
        }
      }
    }

    const candidateVariants = cParams.variants;
    const referenceVariants = rParams.variants;
    let variantRelation = "unspecified";
    let hasMatchingVariant = false;
    for (const param of VARIANT_QUERY_PARAMS) {
      const cValues = candidateVariants.get(param);
      const rValues = referenceVariants.get(param);
      if (cValues && rValues) {
        if (!sameValueList(cValues, rValues)) {
          variantRelation = "conflict";
          break;
        }
        hasMatchingVariant = true;
      }
    }
    if (variantRelation !== "conflict" && hasMatchingVariant) {
      variantRelation = "match";
    }

    return {
      sameOrigin,
      samePath,
      hashRelation,
      queryConflict,
      identityKeyMismatch,
      variantRelation,
      candidateCanonical: candidateCanonical ?? candidateParsed.href,
    };
  }

  function sameParamMaps(first, second) {
    if (first.size !== second.size) return false;
    for (const [key, values] of first.entries()) {
      if (!sameValueList(values, second.get(key))) return false;
    }
    return true;
  }

  function areEquivalentProductURLs(firstParsed, secondParsed) {
    if (!firstParsed || !secondParsed) return false;
    if (firstParsed.origin !== secondParsed.origin || firstParsed.pathname !== secondParsed.pathname) return false;
    if (hashRouteOf(firstParsed) !== hashRouteOf(secondParsed)) return false;
    const firstParams = analyzeProductURLParams(firstParsed);
    const secondParams = analyzeProductURLParams(secondParsed);
    return (
      sameParamMaps(firstParams.nonVariantsExact, secondParams.nonVariantsExact) &&
      sameParamMaps(firstParams.variants, secondParams.variants)
    );
  }

  function applyBrowserVariantParams(aliasCanonical, currentCanonicalURL) {
    if (!aliasCanonical || !currentCanonicalURL) return aliasCanonical;
    const aliasParsed = parseURL(aliasCanonical);
    const currentParsed = parseURL(currentCanonicalURL);
    if (!aliasParsed || !currentParsed) return aliasCanonical;

    const keptEntries = [];
    let modified = false;
    for (const [key, value] of aliasParsed.searchParams.entries()) {
      const lower = key.toLowerCase();
      if (VARIANT_QUERY_PARAMS.includes(lower) && !value) {
        modified = true;
        continue;
      }
      keptEntries.push([key, value]);
    }

    const aliasNonEmptyKeys = new Set(variantEntriesOf(aliasParsed).map(([, lower]) => lower));
    for (const [key, lower, value] of variantEntriesOf(currentParsed)) {
      if (aliasNonEmptyKeys.has(lower)) continue;
      keptEntries.push([key, value]);
      modified = true;
    }

    if (!modified) return aliasCanonical;
    const withVariant = new URL(aliasCanonical);
    withVariant.search = "";
    for (const [key, value] of keptEntries) {
      withVariant.searchParams.append(key, value);
    }
    return canonicalizeProductURL(withVariant.href) ?? aliasCanonical;
  }

  function isConflictingSameOriginListing(relation) {
    return Boolean(
      relation &&
      relation.sameOrigin &&
      (relation.queryConflict || relation.identityKeyMismatch || relation.hashRelation === "conflict"),
    );
  }

  function isCanonicalPathAlias(rawCandidateURL, currentCanonicalURL) {
    if (!rawCandidateURL || !currentCanonicalURL || !isAllowedPageProductURL(rawCandidateURL, location.href)) {
      return false;
    }
    const relation = classifyProductURLRelation(rawCandidateURL, currentCanonicalURL);
    return Boolean(
      relation &&
      relation.sameOrigin &&
      !relation.samePath &&
      !isConflictingSameOriginListing(relation) &&
      relation.variantRelation !== "conflict",
    );
  }

  function addsMissingVariantParam(rawCandidateURL, currentCanonicalURL) {
    const candidateParsed = parseURL(rawCandidateURL, document.baseURI);
    const currentParsed = parseURL(currentCanonicalURL);
    if (!candidateParsed || !currentParsed) return false;
    const currentKeys = new Set(variantEntriesOf(currentParsed).map(([, lower]) => lower));
    return variantEntriesOf(candidateParsed).some(([, lower]) => !currentKeys.has(lower));
  }

  function isCanonicalReferenceURL(rawCandidateURL, currentCanonicalURL) {
    if (!rawCandidateURL || !currentCanonicalURL || !isAllowedPageProductURL(rawCandidateURL, location.href)) {
      return false;
    }
    const relation = classifyProductURLRelation(rawCandidateURL, currentCanonicalURL);
    if (
      !relation ||
      !relation.sameOrigin ||
      isConflictingSameOriginListing(relation) ||
      relation.variantRelation === "conflict" ||
      (relation.samePath && relation.hashRelation === "candidate_omits_root_hash")
    ) {
      return false;
    }
    return !relation.samePath || addsMissingVariantParam(rawCandidateURL, currentCanonicalURL);
  }

  function isEligibleOfferURLRelation(relation, { requireVariantMatch = false } = {}) {
    if (
      !relation ||
      !relation.sameOrigin ||
      !relation.samePath ||
      relation.hashRelation === "conflict" ||
      relation.hashRelation === "candidate_omits_root_hash" ||
      relation.queryConflict ||
      relation.identityKeyMismatch ||
      relation.variantRelation === "conflict"
    ) {
      return false;
    }
    return requireVariantMatch ? relation.variantRelation === "match" : true;
  }

  function isEligibleOfferURL(rawOfferURL, referenceCanonicalURL, { requireVariantMatch = false } = {}) {
    return isEligibleOfferURLRelation(classifyProductURLRelation(rawOfferURL, referenceCanonicalURL), { requireVariantMatch });
  }

  function hasConflictingVariantParam(rawCandidateURL, referenceCanonicalURL) {
    const relation = classifyProductURLRelation(rawCandidateURL, referenceCanonicalURL);
    return Boolean(relation && relation.sameOrigin && relation.variantRelation === "conflict");
  }

  function hasUsablePriceValue(value) {
    if (typeof value === "number") return Number.isFinite(value);
    return typeof value === "string" && collapsed(value).length > 0;
  }

  function firstUsablePriceValue(...values) {
    return values.find(hasUsablePriceValue);
  }

  function trimmedCurrency(raw) {
    if (typeof raw !== "string") return undefined;
    const cleaned = collapsed(raw);
    return cleaned || undefined;
  }

  function currenciesCompatible(first, second) {
    return !first || !second || first.toUpperCase() === second.toUpperCase();
  }

  function samePriceValue(first, second) {
    if (!hasUsablePriceValue(first) || !hasUsablePriceValue(second)) return false;
    const norm = (value) => (typeof value === "number" ? String(value) : (typeof value === "string" ? collapsed(value) : ""));
    const a = norm(first);
    const b = norm(second);
    if (a === b) return true;
    const stripSymbol = (text) => text.replace(STRIP_CURRENCY_PREFIX_PATTERN, "").replace(/,/g, "");
    const aNumText = stripSymbol(a);
    const bNumText = stripSymbol(b);
    return /^\d+(?:\.\d+)?$/.test(aNumText) && /^\d+(?:\.\d+)?$/.test(bNumText) && Number(aNumText) === Number(bNumText);
  }

  const DOLLAR_CURRENCY_CODES = new Set([
    "USD", "CAD", "AUD", "NZD", "HKD", "SGD", "TWD",
    "MXN", "ARS", "CLP", "COP", "UYU", "CUP", "DOP", "CUC",
    "BBD", "BMD", "BND", "BSD", "BZD", "FJD", "GYD", "JMD",
    "KYD", "LRD", "NAD", "SBD", "SRD", "TTD", "XCD", "ZWL",
    "CVE", "NIO", "SVC", "BRL",
  ]);

  function leadingCurrencyFamily(rawPrice) {
    if (typeof rawPrice !== "string") return null;
    const text = collapsed(rawPrice);
    if (!text) return null;
    if (/^CA\$/i.test(text)) return { exact: ["CAD"] };
    if (/^A\$/i.test(text)) return { exact: ["AUD"] };
    if (/^US\$/i.test(text)) return { exact: ["USD"] };
    if (/^NZ\$/i.test(text)) return { exact: ["NZD"] };
    if (/^HK\$/i.test(text)) return { exact: ["HKD"] };
    if (/^S\$/i.test(text)) return { exact: ["SGD"] };
    if (/^NT\$/i.test(text)) return { exact: ["TWD"] };
    if (/^CHF(?:\s|\d)/i.test(text)) return { exact: ["CHF"] };
    if (text.startsWith("$")) return { dollar: true };
    if (text.startsWith("€")) return { exact: ["EUR"] };
    if (text.startsWith("£")) return { exact: ["GBP"] };
    if (text.startsWith("¥")) return { exact: ["JPY", "CNY"] };
    if (text.startsWith("₩")) return { exact: ["KRW"] };
    if (text.startsWith("₹")) return { exact: ["INR"] };
    return null;
  }

  function storefrontPrice(rawPrice, address) {
    const price = collapsed(rawPrice).replace(/^(US|CA|C|AU|A|NZ|HK|NT|S)\s*\$/i, (_, prefix) => {
      const code = prefix.toUpperCase();
      return `${code === "C" ? "CA" : code === "AU" ? "A" : code}$`;
    });
    if (!/\d/.test(price)) return {};
    const family = leadingCurrencyFamily(price) ?? leadingCurrencyFamily(price.at(-1));
    if (family?.exact?.length === 1) return { price, priceCurrency: family.exact[0] };
    // Resolve a bare dollar or yen symbol using the storefront's country.
    const territory = new URL(address).hostname.split(".").at(-1);
    const localCurrency = { com: "USD", ca: "CAD", au: "AUD", nz: "NZD", hk: "HKD", sg: "SGD", mx: "MXN", jp: "JPY", cn: "CNY" }[territory];
    const usesLocalCurrency = (family?.dollar && DOLLAR_CURRENCY_CODES.has(localCurrency))
      || family?.exact?.includes(localCurrency);
    return { price, priceCurrency: usesLocalCurrency ? localCurrency : undefined };
  }

  function currencySymbolMatchesPriceText(rawPrice, rawCurrency) {
    const family = leadingCurrencyFamily(rawPrice);
    if (!family) return true;
    const code = trimmedCurrency(rawCurrency)?.toUpperCase();
    if (!code) return true;
    if (family.dollar) return DOLLAR_CURRENCY_CODES.has(code);
    return family.exact.includes(code);
  }

  function priceSymbolsCompatible(firstPrice, secondPrice) {
    const firstFamily = leadingCurrencyFamily(firstPrice);
    const secondFamily = leadingCurrencyFamily(secondPrice);
    if (!firstFamily || !secondFamily) return true;
    if (firstFamily.dollar && secondFamily.dollar) return true;
    if (firstFamily.dollar) return secondFamily.exact.some((code) => DOLLAR_CURRENCY_CODES.has(code));
    if (secondFamily.dollar) return firstFamily.exact.some((code) => DOLLAR_CURRENCY_CODES.has(code));
    return firstFamily.exact.some((code) => secondFamily.exact.includes(code));
  }

  function findCorroboratingHighSpecCurrency(specList, directPrice, highPrice) {
    const spec = specList.find((entry) => {
      const entryCurrency = trimmedCurrency(entry.priceCurrency);
      if (!entryCurrency) return false;
      if (!currencySymbolMatchesPriceText(directPrice, entryCurrency) || !currencySymbolMatchesPriceText(highPrice, entryCurrency)) {
        return false;
      }
      if (!hasUsablePriceValue(entry.maxPrice) || !samePriceValue(entry.maxPrice, highPrice)) {
        return false;
      }
      const specPrice = firstUsablePriceValue(entry.price, entry.minPrice);
      return !hasUsablePriceValue(specPrice) || samePriceValue(specPrice, directPrice);
    }) ?? null;
    return trimmedCurrency(spec?.priceCurrency);
  }

  function extractOfferPriceFields(offer) {
    const specList = Array.isArray(offer.priceSpecification)
      ? offer.priceSpecification.filter((entry) => entry && typeof entry === "object")
      : (offer.priceSpecification && typeof offer.priceSpecification === "object" ? [offer.priceSpecification] : []);
    const directPrice = firstUsablePriceValue(offer.lowPrice, offer.price);
    const offerCurrency = trimmedCurrency(offer.priceCurrency);

    if (hasUsablePriceValue(directPrice)) {
      let priceCurrency = offerCurrency;
      if (!priceCurrency) {
        const matchedSpec = specList.find((entry) => {
          const entryCurrency = trimmedCurrency(entry.priceCurrency);
          if (!entryCurrency || !currencySymbolMatchesPriceText(directPrice, entryCurrency)) return false;
          const specPrice = firstUsablePriceValue(entry.price, entry.minPrice);
          return samePriceValue(specPrice, directPrice);
        }) ?? null;
        const currencyOnlySpec = matchedSpec ? null : (specList.find((entry) => {
          const entryCurrency = trimmedCurrency(entry.priceCurrency);
          if (!entryCurrency || !currencySymbolMatchesPriceText(directPrice, entryCurrency)) return false;
          return (
            !hasUsablePriceValue(entry.price) &&
            !hasUsablePriceValue(entry.minPrice) &&
            !hasUsablePriceValue(entry.maxPrice)
          );
        }) ?? null);
        priceCurrency = trimmedCurrency(matchedSpec?.priceCurrency) ?? trimmedCurrency(currencyOnlySpec?.priceCurrency);
      }

      let highPrice;
      let selectedHighSpec = null;
      if (hasUsablePriceValue(offer.highPrice)) {
        if (
          currencySymbolMatchesPriceText(offer.highPrice, priceCurrency) &&
          priceSymbolsCompatible(directPrice, offer.highPrice)
        ) {
          highPrice = offer.highPrice;
          if (!priceCurrency) {
            priceCurrency = findCorroboratingHighSpecCurrency(specList, directPrice, highPrice);
          }
        }
      } else {
        const isCompatibleHighSpec = (entry, requireMatchingPrice) => {
          if (!hasUsablePriceValue(entry.maxPrice)) return false;
          const entryCurrency = trimmedCurrency(entry.priceCurrency);
          if (!currenciesCompatible(priceCurrency, entryCurrency)) return false;
          if (!currencySymbolMatchesPriceText(directPrice, entryCurrency)) return false;
          if (!currencySymbolMatchesPriceText(entry.maxPrice, priceCurrency ?? entryCurrency)) return false;
          if (!priceSymbolsCompatible(directPrice, entry.maxPrice)) return false;
          if (requireMatchingPrice) {
            const specPrice = firstUsablePriceValue(entry.price, entry.minPrice);
            return samePriceValue(specPrice, directPrice);
          }
          return !hasUsablePriceValue(entry.price) && !hasUsablePriceValue(entry.minPrice);
        };
        selectedHighSpec = specList.find((entry) => isCompatibleHighSpec(entry, true))
          ?? specList.find((entry) => isCompatibleHighSpec(entry, false))
          ?? null;
        highPrice = selectedHighSpec?.maxPrice;
      }

      if (!priceCurrency && selectedHighSpec) {
        const inheritedCurrency = trimmedCurrency(selectedHighSpec.priceCurrency);
        if (inheritedCurrency && currencySymbolMatchesPriceText(directPrice, inheritedCurrency)) {
          priceCurrency = inheritedCurrency;
        }
      }
      return { price: directPrice, highPrice, priceCurrency };
    }

    const pricedSpec = specList.find((entry) => hasUsablePriceValue(entry.price) || hasUsablePriceValue(entry.minPrice)) ?? null;
    const price = pricedSpec ? firstUsablePriceValue(pricedSpec.price, pricedSpec.minPrice) : undefined;
    let priceCurrency = trimmedCurrency(pricedSpec?.priceCurrency) ?? offerCurrency;
    let highPrice;
    if (
      hasUsablePriceValue(offer.highPrice) &&
      currenciesCompatible(priceCurrency, offerCurrency) &&
      currencySymbolMatchesPriceText(offer.highPrice, priceCurrency ?? offerCurrency) &&
      priceSymbolsCompatible(price, offer.highPrice)
    ) {
      highPrice = offer.highPrice;
      if (!priceCurrency) {
        priceCurrency = findCorroboratingHighSpecCurrency(specList, price, highPrice);
      }
    } else if (
      hasUsablePriceValue(pricedSpec?.maxPrice) &&
      currencySymbolMatchesPriceText(pricedSpec.maxPrice, priceCurrency) &&
      priceSymbolsCompatible(price, pricedSpec.maxPrice)
    ) {
      highPrice = pricedSpec.maxPrice;
    } else {
      const maxSpec = specList.find((entry) => {
        if (!hasUsablePriceValue(entry.maxPrice)) return false;
        if (hasUsablePriceValue(entry.price) || hasUsablePriceValue(entry.minPrice)) return false;
        const entryCurrency = trimmedCurrency(entry.priceCurrency);
        return (
          currenciesCompatible(priceCurrency, entryCurrency) &&
          currencySymbolMatchesPriceText(price, entryCurrency) &&
          currencySymbolMatchesPriceText(entry.maxPrice, priceCurrency ?? entryCurrency) &&
          priceSymbolsCompatible(price, entry.maxPrice)
        );
      }) ?? null;
      highPrice = maxSpec?.maxPrice;
      if (!priceCurrency && maxSpec) {
        const inheritedCurrency = trimmedCurrency(maxSpec.priceCurrency);
        if (inheritedCurrency && currencySymbolMatchesPriceText(price, inheritedCurrency)) {
          priceCurrency = inheritedCurrency;
        }
      }
    }
    return { price, highPrice, priceCurrency };
  }

  function hasProductReferenceConflict(rawURL, references, currentCanonicalURL) {
    if (!rawURL) return false;
    return references.some((ref) => {
      const rel = classifyProductURLRelation(rawURL, ref);
      if (!rel || !rel.sameOrigin) return false;
      const refHasHash = Boolean(hashRouteOf(parseURL(ref)));
      const fatalHashConflict = rel.hashRelation === "conflict" && (ref === currentCanonicalURL || refHasHash);
      return Boolean(
        rel.queryConflict ||
        rel.identityKeyMismatch ||
        rel.variantRelation === "conflict" ||
        fatalHashConflict,
      );
    });
  }

  function extractOfferDetails(offers, referenceCanonicalURLs, currentCanonicalURL = null) {
    if (!offers) return {};
    const list = Array.isArray(offers) ? offers.filter((each) => each && typeof each === "object") : (typeof offers === "object" ? [offers] : []);
    if (list.length === 0) return {};

    const refs = (Array.isArray(referenceCanonicalURLs) ? referenceCanonicalURLs : [referenceCanonicalURLs]).filter(Boolean);
    const parsedRefs = refs.map((ref) => parseURL(canonicalizeProductURL(ref) ?? ref));
    const activeBrowserURL = currentCanonicalURL ?? refs[refs.length - 1] ?? null;
    const activeBrowserParsed = activeBrowserURL ? parseURL(activeBrowserURL) : null;
    const activeBrowserHash = activeBrowserParsed ? hashRouteOf(activeBrowserParsed) : "";
    const candidateRefs = activeBrowserURL && !refs.includes(activeBrowserURL)
      ? [...refs, activeBrowserURL]
      : refs;

    const targetVariants = new Map();
    for (const refParsed of parsedRefs) {
      for (const [key, values] of analyzeProductURLParams(refParsed).variants.entries()) {
        if (!targetVariants.has(key)) {
          targetVariants.set(key, values);
        }
      }
    }
    const browserNonVariants = analyzeProductURLParams(activeBrowserParsed).nonVariantsExact;

    const compareScoredOffers = (a, b) => {
      if (a.hasPrice !== b.hasPrice) return a.hasPrice ? -1 : 1;
      if (a.tier !== b.tier) return b.tier - a.tier;
      if (a.matchedVariantKeys !== b.matchedVariantKeys) return b.matchedVariantKeys - a.matchedVariantKeys;
      if (a.matchedBrowserHash !== b.matchedBrowserHash) return a.matchedBrowserHash ? -1 : 1;
      if (a.matchedBrowserNonVariants !== b.matchedBrowserNonVariants) return b.matchedBrowserNonVariants - a.matchedBrowserNonVariants;
      if (a.inStock !== b.inStock) return a.inStock ? -1 : 1;
      if (a.refIndex !== b.refIndex) return a.refIndex - b.refIndex;
      return a.index - b.index;
    };

    const scoreOfferURL = (offer, rawOfferURL, hasPrice, inStock, index) => {
      const offerCanonical = canonicalizeProductURL(rawOfferURL);
      const offerParsed = offerCanonical ? parseURL(offerCanonical) : parseURL(rawOfferURL, document.baseURI);
      const score = scoreCandidateURLAgainstRefs(
        offerCanonical ?? rawOfferURL,
        refs,
        parsedRefs,
        targetVariants,
        browserNonVariants,
        activeBrowserHash,
        { maxTier: 5, candidateParsed: offerParsed },
      );
      if (!score) return null;
      return {
        offer,
        rawOfferURL,
        hasPrice,
        tier: score.tier,
        matchedVariantKeys: score.matchedVariantKeys,
        matchedBrowserNonVariants: score.matchedBrowserNonVariants,
        matchedBrowserHash: score.matchedBrowserHash,
        inStock,
        refIndex: score.refIndex,
        index,
      };
    };

    const scored = [];
    for (let index = 0; index < list.length; index += 1) {
      const offer = list[index];
      if (!isValidOfferNodeType(offer["@type"])) continue;
      const hasPrice = hasUsablePriceValue(extractOfferPriceFields(offer).price);
      const inStock = /InStock/i.test(availabilityTextOf(offer.availability));
      const { urls: offerURLs, isUnlinked, hasInvalidOrTruncated } = readValidatedOfferURLs(offer);

      if (hasInvalidOrTruncated) continue;

      if (offerURLs.length === 0) {
        if (!isUnlinked) continue;
        scored.push({
          offer,
          rawOfferURL: null,
          hasPrice,
          tier: 1,
          matchedVariantKeys: 0,
          matchedBrowserNonVariants: 0,
          matchedBrowserHash: false,
          inStock,
          refIndex: refs.length,
          index,
        });
        continue;
      }

      if (offerURLs.some((entryURL) => hasProductReferenceConflict(entryURL, candidateRefs, activeBrowserURL))) continue;

      if (refs.length === 0) {
        scored.push({
          offer,
          rawOfferURL: offerURLs[0],
          hasPrice,
          tier: 1,
          matchedVariantKeys: 0,
          matchedBrowserNonVariants: 0,
          matchedBrowserHash: false,
          inStock,
          refIndex: 0,
          index,
        });
        continue;
      }

      if (!offerURLs.every((entryURL) => refs.some((ref) => isEligibleOfferURL(entryURL, ref)))) continue;

      let bestEntry = null;
      for (const rawOfferURL of offerURLs) {
        const entry = scoreOfferURL(offer, rawOfferURL, hasPrice, inStock, index);
        if (entry && (!bestEntry || compareScoredOffers(entry, bestEntry) < 0)) {
          bestEntry = entry;
        }
      }
      if (bestEntry) {
        scored.push(bestEntry);
      }
    }

    if (scored.length === 0) return {};
    scored.sort(compareScoredOffers);

    const chosen = scored[0].offer;
    const priceFields = extractOfferPriceFields(chosen);
    return {
      price: priceFields.price,
      highPrice: priceFields.highPrice,
      priceCurrency: priceFields.priceCurrency,
      availability: humanizeAvailability(chosen.availability),
      offerURL: scored[0].rawOfferURL,
    };
  }

  function extractSchemaURL(value, depth = 0) {
    if (!value || depth > 2) return null;
    if (typeof value === "string") {
      const parsed = parseURL(value, document.baseURI);
      return parsed && isWebAddress(parsed.href) ? parsed.href : null;
    }
    if (Array.isArray(value)) {
      for (const entry of value.slice(0, 4)) {
        const resolved = extractSchemaURL(entry, depth + 1);
        if (resolved) return resolved;
      }
      return null;
    }
    if (typeof value === "object") {
      return extractSchemaURL(value.url ?? value["@id"], depth + 1);
    }
    return null;
  }

  function readValidatedOfferURLs(offer) {
    const raw = offer?.url;
    if (raw === undefined || raw === null) {
      return { urls: [], isUnlinked: true, hasInvalidOrTruncated: false };
    }
    const items = Array.isArray(raw) ? raw : [raw];
    if (items.length === 0 || items.length > 16) {
      return { urls: [], isUnlinked: false, hasInvalidOrTruncated: true };
    }
    const urls = [];
    for (const entry of items) {
      if (typeof entry !== "string" || !collapsed(entry)) {
        return { urls: [], isUnlinked: false, hasInvalidOrTruncated: true };
      }
      const resolved = extractSchemaURL(entry);
      if (!resolved) {
        return { urls: [], isUnlinked: false, hasInvalidOrTruncated: true };
      }
      urls.push(resolved);
    }
    return { urls, isUnlinked: false, hasInvalidOrTruncated: false };
  }

  function validCanonicalLinkRawURL(currentCanonicalURL, raw = document.querySelector("link[rel='canonical']")?.getAttribute("href")) {
    if (!currentCanonicalURL) return null;
    if (!raw || !isAllowedPageProductURL(raw, location.href)) return null;
    const relation = classifyProductURLRelation(raw, currentCanonicalURL);
    if (
      !relation ||
      !relation.sameOrigin ||
      isConflictingSameOriginListing(relation) ||
      relation.variantRelation === "conflict" ||
      (relation.samePath && relation.hashRelation === "candidate_omits_root_hash")
    ) {
      return null;
    }
    return raw;
  }

  function pageCanonicalAliasURL(currentCanonicalURL, rawCanonicalHref) {
    if (!currentCanonicalURL) return null;
    const canonicalLinkRaw = validCanonicalLinkRawURL(currentCanonicalURL, rawCanonicalHref);
    if (!canonicalLinkRaw || !isCanonicalReferenceURL(canonicalLinkRaw, currentCanonicalURL)) {
      return null;
    }
    const canonical = canonicalizeProductURL(canonicalLinkRaw);
    return canonical ? applyBrowserVariantParams(canonical, currentCanonicalURL) : null;
  }

  function scoreCandidateURLAgainstRefs(
    candidateURL,
    refs,
    parsedRefs,
    targetVariants,
    browserNonVariants,
    activeBrowserHash,
    { maxTier = 4, candidateParsed: preParsedCandidate = null } = {},
  ) {
    const candidateParsed = preParsedCandidate ?? parseURL(candidateURL);
    if (!candidateParsed) return null;
    const candidateParams = analyzeProductURLParams(candidateParsed);
    const candidateVariants = candidateParams.variants;
    let matchedVariantKeys = 0;
    for (const [key, targetValues] of targetVariants.entries()) {
      if (sameValueList(candidateVariants.get(key), targetValues)) {
        matchedVariantKeys += 1;
      }
    }
    const matchesAllTargetVariants = targetVariants.size > 0 && matchedVariantKeys === targetVariants.size;

    const candidateNonVariants = candidateParams.nonVariantsExact;
    let matchedBrowserNonVariants = 0;
    for (const [key, browserValues] of browserNonVariants.entries()) {
      if (sameValueList(candidateNonVariants.get(key), browserValues)) {
        matchedBrowserNonVariants += 1;
      }
    }
    const matchedBrowserHash = Boolean(activeBrowserHash && hashRouteOf(candidateParsed) === activeBrowserHash);

    let bestTier = 0;
    let bestRefIndex = refs.length;
    for (let refIndex = 0; refIndex < refs.length; refIndex += 1) {
      const relation = parsedRefs?.[refIndex]
        ? classifyParsedProductURLRelation(candidateParsed, parsedRefs[refIndex], candidateURL)
        : classifyProductURLRelation(candidateURL, refs[refIndex]);
      if (!isEligibleOfferURLRelation(relation)) continue;
      const isExact = areEquivalentProductURLs(candidateParsed, parsedRefs[refIndex]);
      let tier = (maxTier === 5 || (targetVariants.size === 0 && candidateVariants.size === 0)) ? 1 : 0;
      if (isExact && (targetVariants.size === 0 || matchesAllTargetVariants)) {
        tier = maxTier;
      } else if (matchesAllTargetVariants) {
        tier = maxTier - 1;
      } else if (matchedVariantKeys > 0) {
        tier = maxTier - 2;
      } else if (isExact) {
        tier = maxTier === 5 ? 2 : 1;
      }
      if (tier > bestTier || (tier === bestTier && refIndex < bestRefIndex)) {
        bestTier = tier;
        bestRefIndex = refIndex;
      }
    }

    if (bestTier <= 0) return null;
    return {
      tier: bestTier,
      matchedVariantKeys,
      matchedBrowserNonVariants,
      matchedBrowserHash,
      refIndex: bestRefIndex,
    };
  }

  function compareURLMatchScores(a, b) {
    if ((a.hasMismatchedIdentity ?? false) !== (b.hasMismatchedIdentity ?? false)) {
      return a.hasMismatchedIdentity ? 1 : -1;
    }
    if (a.tier !== b.tier) return b.tier - a.tier;
    if (a.matchedVariantKeys !== b.matchedVariantKeys) return b.matchedVariantKeys - a.matchedVariantKeys;
    if (a.matchedBrowserHash !== b.matchedBrowserHash) return a.matchedBrowserHash ? -1 : 1;
    if (a.matchedBrowserNonVariants !== b.matchedBrowserNonVariants) return b.matchedBrowserNonVariants - a.matchedBrowserNonVariants;
    if ((a.isPrimaryMainEntity ?? false) !== (b.isPrimaryMainEntity ?? false)) return a.isPrimaryMainEntity ? -1 : 1;
    if ((a.sourceRank ?? 0) !== (b.sourceRank ?? 0)) return (a.sourceRank ?? 0) - (b.sourceRank ?? 0);
    if ((a.hasValidOffer ?? true) !== (b.hasValidOffer ?? true)) return (a.hasValidOffer ?? true) ? -1 : 1;
    if (a.refIndex !== b.refIndex) return a.refIndex - b.refIndex;
    return a.index - b.index;
  }


  function extractPageIdentityURL(rawMainEntityOfPage) {
    if (!rawMainEntityOfPage) return null;
    if (typeof rawMainEntityOfPage === "string") return extractSchemaURL(rawMainEntityOfPage);
    if (Array.isArray(rawMainEntityOfPage)) {
      for (const entry of rawMainEntityOfPage.slice(0, 4)) {
        const resolved = extractPageIdentityURL(entry);
        if (resolved) return resolved;
      }
      return null;
    }
    if (typeof rawMainEntityOfPage === "object") {
      if (rawMainEntityOfPage["@type"] !== undefined && !isPageSchemaType(rawMainEntityOfPage["@type"])) {
        return null;
      }
      return extractSchemaURL(rawMainEntityOfPage.url ?? rawMainEntityOfPage["@id"]);
    }
    return null;
  }

  function flattenInlineOffers(rawOffers, depth = 0, out = []) {
    if (!rawOffers || depth > 2 || out.length >= 64) return out;
    const list = Array.isArray(rawOffers) ? rawOffers : [rawOffers];
    for (const item of list) {
      if (out.length >= 64) break;
      if (!item || typeof item !== "object" || Array.isArray(item)) continue;
      if (!isValidOfferNodeType(item["@type"])) continue;
      if (item.offers) {
        const children = [];
        flattenInlineOffers(item.offers, depth + 1, children);
        for (const child of children) {
          if (out.length >= 64) break;
          const inherited = (
            (item.url && !child.url) ||
            (item.priceCurrency && !child.priceCurrency) ||
            (item.availability && !child.availability)
          )
            ? {
                ...child,
                ...(item.url && !child.url ? { url: item.url } : {}),
                ...(item.priceCurrency && !child.priceCurrency ? { priceCurrency: item.priceCurrency } : {}),
                ...(item.availability && !child.availability ? { availability: item.availability } : {}),
              }
            : child;
          out.push(inherited);
        }
        if (hasUsablePriceValue(firstUsablePriceValue(item.lowPrice, item.price)) && out.length < 64) {
          out.push(item);
        }
      } else {
        out.push(item);
      }
    }
    return out;
  }

  function extractJsonLdProduct(currentCanonicalURL, canonicalLinkHref) {
    const scripts = Array.from(document.querySelectorAll("script[type='application/ld+json']")).slice(0, 16);
    if (scripts.length === 0) return { product: null, sawItemList: false };

    const pageCanonical = pageCanonicalAliasURL(currentCanonicalURL, canonicalLinkHref);
    const matchRefs = [currentCanonicalURL, pageCanonical].filter(Boolean);
    const parsedMatchRefs = matchRefs.map((ref) => parseURL(ref));
    const currentParsed = parseURL(currentCanonicalURL);
    const activeBrowserHash = currentParsed ? hashRouteOf(currentParsed) : "";
    const browserNonVariants = analyzeProductURLParams(currentParsed).nonVariantsExact;
    const targetVariants = new Map();
    for (const refParsed of parsedMatchRefs) {
      for (const [key, values] of analyzeProductURLParams(refParsed).variants.entries()) {
        if (!targetVariants.has(key)) targetVariants.set(key, values);
      }
    }

    let sawItemList = false;
    const rawProducts = [];
    let visitedNodes = 0;

    const pageNodeMatchesCurrentPage = (pageNode) => {
      const pageURL = extractSchemaURL(pageNode.url ?? pageNode["@id"]);
      if (!pageURL) return true;
      if (!isAllowedPageProductURL(pageURL, location.href)) return false;
      const rel = classifyProductURLRelation(pageURL, currentCanonicalURL);
      if (!rel || isConflictingSameOriginListing(rel) || rel.variantRelation === "conflict") return false;
      return Boolean(rel.samePath || isCanonicalPathAlias(pageURL, currentCanonicalURL));
    };

    const collectNodes = (value, { depth = 0, isPrimaryMainEntity = false } = {}) => {
      if (!value || typeof value !== "object" || depth > 6 || visitedNodes >= 512) return;
      if (Array.isArray(value)) {
        for (const item of value) {
          if (visitedNodes >= 512) break;
          collectNodes(item, { depth: depth + 1, isPrimaryMainEntity });
        }
        return;
      }
      visitedNodes += 1;
      if (Array.isArray(value["@graph"])) {
        collectNodes(value["@graph"], { depth: depth + 1, isPrimaryMainEntity });
      }
      if (isItemListSchemaType(value["@type"])) {
        sawItemList = true;
        return;
      }
      if (isProductGroupSchemaType(value["@type"]) || isProductSchemaType(value["@type"])) {
        rawProducts.push({ node: value, isPrimaryMainEntity });
        return;
      }
      if (isPageSchemaType(value["@type"]) && value.mainEntity) {
        if (pageNodeMatchesCurrentPage(value)) {
          collectNodes(value.mainEntity, { depth: depth + 1, isPrimaryMainEntity: true });
        }
      }
    };

    for (const script of scripts) {
      const text = script.textContent;
      if (!text || text.length > 262_144) continue;
      let parsed;
      try {
        parsed = JSON.parse(text);
      } catch {
        continue;
      }
      collectNodes(parsed);
    }

    if (rawProducts.length === 0) return { product: null, sawItemList };

    const buildEntry = (node, inherited = {}, { isPrimaryMainEntity = false, fallbackOffers = [] } = {}) => {
      const ownURL = extractSchemaURL(node.url);
      const rawURL = ownURL ?? inherited.url ?? null;
      const pageIdentityURL = extractPageIdentityURL(node.mainEntityOfPage) ?? inherited.pageIdentityURL ?? null;
      const canonicalEntityURL = rawURL ? canonicalizeProductURL(rawURL) : null;
      const canonicalPageIdentityURL = pageIdentityURL ? canonicalizeProductURL(pageIdentityURL) : null;

      const checkConflict = (raw) => {
        if (!raw) return { listing: false, variant: false };
        if (!isAllowedPageProductURL(raw, location.href)) return { listing: true, variant: false };
        const rel = classifyProductURLRelation(raw, currentCanonicalURL);
        const listing = Boolean(!rel || isConflictingSameOriginListing(rel));
        const variant = Boolean(
          hasConflictingVariantParam(raw, currentCanonicalURL) ||
          (pageCanonical && hasConflictingVariantParam(raw, pageCanonical)),
        );
        return { listing, variant };
      };

      const urlConflict = checkConflict(rawURL);
      const pageIdConflict = !ownURL ? checkConflict(pageIdentityURL) : { listing: false, variant: false };
      const hasListingConflict = urlConflict.listing || pageIdConflict.listing;
      const hasVariantConflict = urlConflict.variant || pageIdConflict.variant;

      const offerRefs = [];
      const addOfferRef = (ref) => {
        if (ref && !offerRefs.includes(ref)) offerRefs.push(ref);
      };
      if (canonicalEntityURL && !urlConflict.listing && !urlConflict.variant) {
        addOfferRef(canonicalEntityURL);
      }
      if (currentCanonicalURL) addOfferRef(currentCanonicalURL);
      if (pageCanonical) addOfferRef(pageCanonical);
      if (canonicalPageIdentityURL && !pageIdConflict.listing && !pageIdConflict.variant) {
        addOfferRef(canonicalPageIdentityURL);
      }

      let offerDetails = {};
      if (!hasListingConflict && !hasVariantConflict) {
        const ownOffers = flattenInlineOffers(node.offers);
        offerDetails = ownOffers.length > 0
          ? extractOfferDetails(ownOffers, offerRefs, currentCanonicalURL)
          : {};
        if (!hasUsablePriceValue(offerDetails.price) && fallbackOffers.length > 0) {
          const fallbackDetails = extractOfferDetails(fallbackOffers, offerRefs, currentCanonicalURL);
          if (hasUsablePriceValue(fallbackDetails.price) || !offerDetails.availability) {
            offerDetails = { ...offerDetails, ...fallbackDetails };
          }
        }
      }

      const name = collapsed(node.name) || inherited.name || "";
      const brand = extractBrandName(node.brand ?? node.manufacturer) || inherited.brand || "";
      const sku = collapsed(typeof node.sku === "string" || typeof node.sku === "number" ? String(node.sku) : "") ||
        collapsed(typeof node.mpn === "string" || typeof node.mpn === "number" ? String(node.mpn) : "") ||
        "";
      const heroImage = extractProductImageValue(node.image) ?? inherited.heroImage ?? null;
      const description = cleanProductDescription(node.description) || inherited.description || "";

      return {
        name,
        brand,
        sku,
        heroImage,
        description,
        url: rawURL,
        explicitURL: Boolean(ownURL),
        pageIdentityURL,
        offerURL: offerDetails.offerURL ?? null,
        price: offerDetails.price,
        highPrice: offerDetails.highPrice,
        priceCurrency: offerDetails.priceCurrency ?? "",
        availability: offerDetails.availability ?? "",
        hasListingConflict,
        hasVariantConflict,
        isPrimaryMainEntity,
      };
    };

    const scoreEntry = (entry, index, extraRefs = []) => {
      const refs = extraRefs.length > 0 ? [...matchRefs, ...extraRefs] : matchRefs;
      const parsedRefs = extraRefs.length > 0 ? refs.map((ref) => parseURL(ref)) : parsedMatchRefs;
      const candidates = [
        entry.url && isAllowedPageProductURL(entry.url, location.href) ? { raw: entry.url, sourceRank: 0, maxTier: 5 } : null,
        entry.offerURL && isAllowedPageProductURL(entry.offerURL, location.href) ? { raw: entry.offerURL, sourceRank: 1, maxTier: 5 } : null,
        entry.pageIdentityURL && isAllowedPageProductURL(entry.pageIdentityURL, location.href)
          ? { raw: entry.pageIdentityURL, sourceRank: 2, maxTier: 5 }
          : null,
      ].filter(Boolean);

      let best = null;
      for (const candidate of candidates) {
        const canonical = canonicalizeProductURL(candidate.raw);
        if (!canonical) continue;
        const score = scoreCandidateURLAgainstRefs(
          canonical,
          refs,
          parsedRefs,
          targetVariants,
          browserNonVariants,
          activeBrowserHash,
          { maxTier: candidate.maxTier },
        );
        if (!score) continue;
        const shaped = {
          entry,
          tier: score.tier,
          matchedVariantKeys: score.matchedVariantKeys,
          matchedBrowserNonVariants: score.matchedBrowserNonVariants,
          matchedBrowserHash: score.matchedBrowserHash,
          isPrimaryMainEntity: entry.isPrimaryMainEntity,
          sourceRank: candidate.sourceRank,
          hasValidOffer: hasUsablePriceValue(entry.price),
          hasMismatchedIdentity: entry.hasListingConflict || entry.hasVariantConflict,
          refIndex: score.refIndex,
          index,
        };
        if (!best || compareURLMatchScores(shaped, best) < 0) {
          best = shaped;
        }
      }
      return best;
    };

    const expandedEntries = [];
    for (const { node, isPrimaryMainEntity } of rawProducts) {
      const groupOffers = flattenInlineOffers(node.offers);
      const rawVariants = Array.isArray(node.hasVariant)
        ? node.hasVariant
        : (node.hasVariant && typeof node.hasVariant === "object" ? [node.hasVariant] : []);
      const inlineVariants = rawVariants
        .filter((variant) => variant && typeof variant === "object" && !Array.isArray(variant) && isProductSchemaType(variant["@type"]))
        .slice(0, 1500);

      if (isProductGroupSchemaType(node["@type"]) && inlineVariants.length > 0) {
        const inherited = {
          name: collapsed(node.name),
          brand: extractBrandName(node.brand ?? node.manufacturer),
          heroImage: extractProductImageValue(node.image),
          description: cleanProductDescription(node.description),
          url: extractSchemaURL(node.url),
          pageIdentityURL: extractPageIdentityURL(node.mainEntityOfPage),
        };
        const variantEntries = inlineVariants.map((variant) =>
          buildEntry(variant, inherited, { isPrimaryMainEntity, fallbackOffers: groupOffers }),
        );
        const groupAliasRef = inherited.url && isCanonicalPathAlias(inherited.url, currentCanonicalURL)
          ? applyBrowserVariantParams(canonicalizeProductURL(inherited.url), currentCanonicalURL)
          : null;
        const variantExtraRefs = groupAliasRef && !matchRefs.includes(groupAliasRef) ? [groupAliasRef] : [];
        const scoredVariants = [];
        for (let i = 0; i < variantEntries.length; i += 1) {
          const scored = scoreEntry(variantEntries[i], i, variantExtraRefs);
          if (scored) scoredVariants.push(scored);
        }
        if (scoredVariants.length > 0) {
          scoredVariants.sort(compareURLMatchScores);
          expandedEntries.push(scoredVariants[0].entry);
        } else if (targetVariants.size === 0) {
          const nonConflicting = variantEntries.find((entry) => !entry.hasListingConflict && !entry.hasVariantConflict && hasUsablePriceValue(entry.price))
            ?? variantEntries.find((entry) => !entry.hasListingConflict && !entry.hasVariantConflict)
            ?? variantEntries[0];
          if (nonConflicting) expandedEntries.push(nonConflicting);
        } else {
          expandedEntries.push(buildEntry(node, {}, { isPrimaryMainEntity }));
        }
      } else {
        expandedEntries.push(buildEntry(node, {}, { isPrimaryMainEntity }));
      }
    }

    const eligible = expandedEntries.filter((entry) => {
      if (entry.url && !isAllowedPageProductURL(entry.url, location.href)) return false;
      return Boolean(entry.name || hasUsablePriceValue(entry.price) || entry.heroImage);
    });
    if (eligible.length === 0) return { product: null, sawItemList };

    const scoredEntries = [];
    for (let i = 0; i < eligible.length; i += 1) {
      const scored = scoreEntry(eligible[i], i);
      if (scored) scoredEntries.push(scored);
    }

    if (scoredEntries.length > 0) {
      scoredEntries.sort(compareURLMatchScores);
      return { product: scoredEntries[0].entry, sawItemList };
    }

    if (sawItemList) return { product: null, sawItemList };

    const primaryMainEntities = eligible.filter((entry) => entry.isPrimaryMainEntity);
    if (primaryMainEntities.length === 1 && !primaryMainEntities[0].hasListingConflict) {
      return { product: primaryMainEntities[0], sawItemList };
    }

    const nonConflicting = eligible.filter((entry) => !entry.hasListingConflict);
    if (nonConflicting.length === 1) {
      return { product: nonConflicting[0], sawItemList };
    }

    const distinctURLs = new Set(eligible.map((entry) => entry.url).filter(Boolean));
    if (distinctURLs.size <= 1 && eligible.length === 1) {
      return { product: eligible[0], sawItemList };
    }
    return { product: null, sawItemList };
  }

  function isProductMicrodataElement(element) {
    return element instanceof Element &&
      element.hasAttribute("itemscope") &&
      /schema\.org\/(?:Individual)?Product(?:Group)?(?:\/|$)/i.test(element.getAttribute("itemtype") ?? "");
  }

  function readMicrodataPropValue(element) {
    if (!element) return "";
    if (element.localName === "meta") return collapsed(element.getAttribute("content"));
    if (element.localName === "link" || element.localName === "a") {
      return collapsed(element.getAttribute("href")) || collapsed(element.textContent);
    }
    if (element.localName === "img") return bestImageAddress(element) ?? "";
    if (element.localName === "data") return collapsed(element.getAttribute("value")) || collapsed(element.textContent);
    return collapsed(element.getAttribute("content")) || collapsed(element.textContent);
  }

  function extractMicrodataProduct(root, matchElements, { isCard = false } = {}) {
    if (!root) return null;
    const propElement = (name, allowedScopeSelector = null) => {
      for (const candidate of matchElements(root, `[itemprop~='${name}']`)) {
        const owner = candidate.parentElement?.closest("[itemscope]");
        if (!owner || owner === root || (allowedScopeSelector && owner.matches(allowedScopeSelector))) {
          return candidate;
        }
      }
      return null;
    };

    const nameElement = propElement("name");
    const name =
      readMicrodataPropValue(nameElement) ||
      (isCard ? collapsed(root.querySelector("h1, h2, h3, a[href]")?.textContent) : "");
    const brandElement = propElement("brand") ?? propElement("manufacturer");
    const brand = extractBrandName(
      brandElement?.hasAttribute("itemscope")
        ? (collapsed(brandElement.querySelector("[itemprop~='name']")?.textContent) || readMicrodataPropValue(brandElement))
        : readMicrodataPropValue(brandElement),
    );
    const offerScopeSelector = "[itemprop~='offers'], [itemprop~='priceSpecification']";
    const price = readMicrodataPropValue(propElement("price", offerScopeSelector)) ||
      readMicrodataPropValue(propElement("lowPrice", offerScopeSelector));
    const priceCurrency = readMicrodataPropValue(propElement("priceCurrency", offerScopeSelector)).toUpperCase();
    const availability = humanizeAvailability(readMicrodataPropValue(propElement("availability", offerScopeSelector)));
    const sku = readMicrodataPropValue(propElement("sku")) || readMicrodataPropValue(propElement("mpn"));
    const description = cleanProductDescription(readMicrodataPropValue(propElement("description")));
    const imageEl = propElement("image") ?? root.querySelector("img");
    const heroImage = imageEl instanceof HTMLImageElement
      ? bestImageAddress(imageEl)
      : extractProductImageValue(readMicrodataPropValue(imageEl));

    const nameLinkElement = nameElement
      ? (nameElement.closest("a[href]") ?? nameElement.querySelector("a[href]"))
      : null;
    const urlElement = propElement("url") ?? nameLinkElement ?? (isCard ? (root.querySelector("a[href]") ?? root.closest("a[href]")) : null);
    const rawURL = urlElement
      ? (urlElement.getAttribute("href") ?? urlElement.getAttribute("content") ?? null)
      : null;

    if (!name && !price && !heroImage) return null;
    return { name, brand, price, priceCurrency, availability, sku, heroImage, description, url: rawURL };
  }

  function extractOpenGraphProduct() {
    const meta = (property) => collapsed(document.querySelector(`meta[property='${property}']`)?.getAttribute("content"));
    const ogType = meta("og:type").toLowerCase();
    const price = meta("product:price:amount") || meta("og:price:amount");
    const priceCurrency = (meta("product:price:currency") || meta("og:price:currency")).toUpperCase();
    const brand = meta("product:brand") || meta("og:brand");
    const title = meta("og:title");
    const rawImage = document.querySelector("meta[property='og:image:secure_url'], meta[property='og:image']")?.getAttribute("content");
    const heroImage = extractProductImageValue(rawImage);
    const merchant = meta("og:site_name");
    const description = cleanProductDescription(
      meta("og:description") || collapsed(document.querySelector("meta[name='description']")?.getAttribute("content")),
    );
    const url = meta("og:url") || null;
    const hasSignal = /^product(?:\.item)?$|^og:product$/i.test(ogType) || Boolean(price);
    return { hasSignal, name: title, brand, price, priceCurrency, heroImage, merchant, description, url };
  }


  function visibleElementText(element) {
    if (!element) return "";
    const walker = document.createTreeWalker(element, NodeFilter.SHOW_TEXT, {
      acceptNode(node) {
        const parent = node.parentElement;
        if (!parent) return NodeFilter.FILTER_REJECT;
        if (parent.closest("script, style, noscript, template")) return NodeFilter.FILTER_REJECT;
        return NodeFilter.FILTER_ACCEPT;
      },
    });
    const parts = [];
    let visited = 0;
    let totalLength = 0;
    for (let node = walker.nextNode(); node && visited < 4096 && totalLength < 50_000; node = walker.nextNode()) {
      visited += 1;
      const chunk = node.nodeValue ?? "";
      parts.push(chunk);
      totalLength += chunk.length;
    }
    return collapsed(parts.join(" "));
  }

  function amazonPriceAt(elements, address) {
    for (const element of elements) {
      if (!isVisibleElement(element) || element.closest("[data-a-strike='true'], .apex-basisprice-value, del, s")) continue;
      const displayedAmounts = [
        element.querySelector(".a-offscreen")?.textContent,
        element.querySelector(":scope > [aria-hidden='true']")?.textContent,
        visibleElementText(element),
      ];
      const amount = displayedAmounts.map(collapsed).find((text) => (
        /^(?:[A-Z]{1,3}\s*)?(?:\p{Sc}\s*)?\d[\d., ]*(?:\s*(?:\p{Sc}|[A-Z]{3}))?$/u.test(text)
      ));
      if (amount) return storefrontPrice(amount, address);
    }
    return null;
  }

  function amazonPhysicalOffer(address, asin, name) {
    const primaryPrices = document.querySelectorAll(
      "#corePriceDisplay_desktop_feature_div .a-price, #corePrice_feature_div .a-price, #apex_desktop .a-price, #buybox .a-price, #price_inside_buybox, #priceblock_ourprice, #priceblock_dealprice",
    );
    const primary = amazonPriceAt(Array.from(primaryPrices).filter((element) => (
      !element.closest("#twister_feature_div, #aod-container, #usedBuyBox, #usedBuySection")
    )), address);
    if (primary) return primary;

    const selectedSwatch = document.querySelectorAll(`#twister_feature_div [data-asin='${asin}'] .apex-pricetopay-value`);
    const selected = amazonPriceAt(selectedSwatch, address);
    if (selected) return selected;

    // The drawer may quote used and business prices for the same ASIN.
    const drawer = document.querySelector("#aod-container");
    const title = visibleElementText(drawer?.querySelector("#aod-asin-title-text"));
    if (!drawer || !isVisibleElement(drawer) || (title !== name && !title.startsWith(`${name} |`))) return {};
    const offers = drawer.querySelectorAll("#aod-pinned-offer, #aod-offer-list [id='aod-offer']");
    for (const offer of offers) {
      const condition = visibleElementText(offer.querySelector("#aod-offer-heading, #aod-pinned-offer-heading"));
      if (!/^New$/i.test(condition) || !isVisibleElement(offer)) continue;
      const price = amazonPriceAt(offer.querySelectorAll("#aod-offer-price .a-price, #aod-price-0 .a-price"), address);
      if (price) return price;
    }
    return {};
  }

  function extractAmazonDomProduct(currentCanonicalURL) {
    const asin = /^https:\/\/www\.amazon\.[^/]+\/dp\/([A-Z0-9]{10})$/.exec(currentCanonicalURL)?.[1];
    if (!asin) return null;
    const name = collapsed(document.querySelector("#productTitle, #title")?.textContent);
    if (!name) return null;
    const byline = document.querySelector("#bylineInfo");
    const bylineText = visibleElementText(byline);
    const selectedFormat = document.querySelector("#tmmSwatches .swatchElement.selected");
    const kindleOffer = document.querySelector("#kindle-price");
    const isKindle = selectedFormat
      ? selectedFormat.id === "tmm-grid-swatch-KINDLE"
      : Boolean(kindleOffer || /\bFormat:\s*Kindle Edition\b/i.test(bylineText));
    const imageEl = document.querySelector("#landingImage, #imgBlkFront");
    const hiResRaw = imageEl?.getAttribute("data-old-hires");
    const heroImage = (hiResRaw ? extractProductImageValue(hiResRaw) : null) ?? bestImageAddress(imageEl);
    const availability = visibleElementText(document.querySelector("#availability"));
    const product = { name, heroImage, availability, merchant: hostDetail(currentCanonicalURL), url: currentCanonicalURL };
    if (isKindle) {
      // Other formats and recommendations also expose .a-price, even before the ebook offer.
      const buyBox = storefrontPrice(visibleElementText(kindleOffer), currentCanonicalURL);
      const offer = buyBox.price ? buyBox : storefrontPrice(
        visibleElementText(selectedFormat?.querySelector(".ebook-price-value")), currentCanonicalURL,
      );
      const authors = Array.from(byline?.querySelectorAll(".author > a") ?? [], visibleElementText).filter(Boolean);
      return { ...product, ...offer, isKindle, author: [...new Set(authors)].join(", "), format: "Kindle Edition" };
    }
    const storeLink = document.querySelector("a#visitStoreDesktopUrl[href]");
    const storeURL = parseURL(storeLink?.href);
    const storeBrand = storeURL?.origin === location.origin && /^\/stores\//i.test(storeURL.pathname)
      ? /^Visit the\s+(.+?)\s+Store$/i.exec(visibleElementText(storeLink))?.[1]
      : undefined;
    const bylineBrand = bylineText
      .replace(/^Visit the\s+(.+?)\s+Store$/i, "$1")
      .replace(/^Brand:\s*/i, "").trim();
    const overviewBrandCandidates = document.querySelectorAll(
      "#productOverview_feature_div .po-brand .po-break-word, #productOverview_feature_div tr.po-brand td:last-child, .po-brand .po-break-word, tr.po-brand td:last-child",
    );
    const overviewBrand = Array.from(overviewBrandCandidates)
      .filter(isVisibleElement)
      .map(visibleElementText)
      .find(Boolean);
    const brand = byline?.querySelector(".author") ? undefined : bylineBrand || storeBrand || overviewBrand || undefined;
    return { ...product, brand, ...amazonPhysicalOffer(currentCanonicalURL, asin, name) };
  }

  function bellroyProductCandidate(currentCanonicalURL) {
    const address = canonicalizeProductURL(currentCanonicalURL, true);
    if (!/^https:\/\/(?:www\.)?bellroy\.com\/(?:[a-z]{2}(?:-[a-z]{2})?\/)?products\/[^/?#]+\/?(?:\?|$)/i.test(address)) return null;
    const title = document.querySelector("article h1");
    const article = title?.closest("article");
    if (!article) return null;
    const offers = Array.from(article.querySelectorAll("bellroy-price-product-viewed[data-id]")).filter(isVisibleElement);
    if (offers.length !== 1) return null;
    const [offer] = offers;
    const sku = offer.getAttribute("data-id");
    const priceGroup = offer.closest("[data-sku-code]");
    if (!/^[A-Z0-9-]{1,64}$/i.test(sku) || priceGroup?.getAttribute("data-sku-code") !== sku) return null;

    const images = article.querySelectorAll("bellroy-slider [data-component='target-feature-slider'] [data-component='slide'][id='slide-0'] img");
    const hero = Array.from(images).find((image) => (
      image.closest("[data-sku-code]")?.getAttribute("data-sku-code") === sku && isVisibleElement(image)
    ));
    const heroImage = bestImageAddress(hero);
    if (!heroImage) return null;

    const currencyAmount = "bellroy-number-format[format='currency']";
    const discount = Array.from(priceGroup.querySelectorAll(`.HypotheticalDiscount ${currencyAmount}`)).find(isVisibleElement);
    const amount = discount ?? offer.querySelector(currencyAmount);
    const priceCurrency = amount?.getAttribute("currency")?.toUpperCase();
    const { price } = storefrontPrice(visibleElementText(amount), address);
    if (!price || !/^[A-Z]{3}$/.test(priceCurrency)) return null;

    const purchase = article.querySelector("button.HtmlProductAddToCart");
    const availability = purchase && !purchase.disabled && isVisibleElement(purchase) ? "In stock" : undefined;
    const og = extractOpenGraphProduct();
    const description = og.url && withoutQuery(og.url) === withoutQuery(address) ? og.description : undefined;
    return buildProductCandidate({
      name: visibleElementText(title), price, priceCurrency, brand: "Bellroy", merchant: hostDetail(address),
      sku, availability, heroImage, description,
    }, address);
  }

  function ebaySearchCardCandidate(path) {
    const territory = EBAY_HOST_PATTERN.exec(location.hostname)?.[1];
    if (!territory || /^\/itm\//i.test(location.pathname)) return null;
    const card = path.find((node) => node instanceof Element && node.matches("li.s-card[data-listingid]"));
    if (!card) return null;
    const listingId = card.getAttribute("data-listingid");
    if (!/^\d+$/.test(listingId)) return null;
    const title = card.querySelector(".s-card__title");
    const link = title?.closest("a[href]");
    const address = link && canonicalizeProductURL(link.href);
    // eBay renders placeholder cards with a dummy link and a different listing ID.
    if (!address || withoutQuery(address) !== `https://www.ebay.${territory}/itm/${listingId}`) return null;

    const name = Array.from(title.childNodes, (node) => (
      node instanceof Element && node.classList.contains("clipped") ? "" : node.textContent
    )).join("");
    const subtitle = card.querySelector(".s-card__subtitle")?.firstElementChild;
    const brand = /^(.*?)\s*·$/.exec(collapsed(subtitle?.textContent))?.[1];
    const offer = storefrontPrice(visibleElementText(card.querySelector(".s-card__price")), address);
    const heroImage = bestImageAddress(card.querySelector("img.s-card__image"));
    return buildProductCandidate({ name, brand, ...offer, heroImage, merchant: "eBay" }, address);
  }

  // The visible listbox can change while eBay's URL, purchase links, and JSON-LD
  // still describe the initial variation. Its inline model maps option names to IDs.
  function ebayVariationModel() {
    const marker = /"MSKU"\s*:\s*(?=\{\s*"_type"\s*:\s*"VariationViewModel")/;
    for (const script of document.scripts) {
      if (script.hasAttribute("src")) continue;
      const source = script.textContent;
      if (source.length > 2_000_000) continue;
      const match = marker.exec(source);
      if (!match) continue;
      const start = match.index + match[0].length;
      const tokens = /"(?:[^"\\]|\\[\s\S])*"|[{}]/g;
      tokens.lastIndex = start;
      let depth = 0;
      for (let token; (token = tokens.exec(source));) {
        if (token[0] === "{") depth += 1;
        if (token[0] === "}") depth -= 1;
        if (depth !== 0) continue;
        try {
          return JSON.parse(source.slice(start, tokens.lastIndex));
        } catch {
          break;
        }
      }
    }
    return null;
  }

  function selectedEbayVariation(controls, model) {
    if (!Array.isArray(model?.selectMenus) || controls.length !== model.selectMenus.length) return null;
    let matchingIds = null;
    const pictureIndices = new Set();
    for (const [index, control] of controls.entries()) {
      const menu = model.selectMenus[index];
      const label = collapsed(control.querySelector(".btn__label")?.textContent).replace(/\s*:\s*$/, "");
      if (!label || label !== menu?.displayLabel || !Array.isArray(menu.menuItemValueIds)) return null;
      const listbox = document.getElementById(control.getAttribute("aria-controls"));
      const selected = listbox?.querySelectorAll("[role='option'][aria-selected='true'][data-sku-value-name]");
      if (listbox?.getAttribute("role") !== "listbox" || selected?.length !== 1) return null;
      const value = selected[0].getAttribute("data-sku-value-name");
      const optionIds = menu.menuItemValueIds.filter((id) => model.menuItemMap?.[id]?.valueName === value);
      if (optionIds.length !== 1) return null;
      const optionId = optionIds[0];
      const ids = model.menuItemMap[optionId].matchingVariationIds;
      if (!Array.isArray(ids)) return null;
      const variationIds = ids.map(String).filter((id) => /^\d{1,15}$/.test(id));
      matchingIds = new Set(variationIds.filter((id) => !matchingIds || matchingIds.has(id)));
      const pictureIndex = model.menuItemPictureIndexMap?.[optionId]?.[0];
      if (Number.isSafeInteger(pictureIndex) && pictureIndex >= 0) pictureIndices.add(pictureIndex);
    }
    if (matchingIds?.size !== 1) return null;
    const [id] = matchingIds;
    const [pictureIndex] = pictureIndices.size === 1 ? pictureIndices : [];
    return { id, pictureIndex };
  }

  function ebayVariationCandidates(canonicalURL) {
    const address = new URL(canonicalURL);
    if (!EBAY_HOST_PATTERN.test(address.hostname) || !/^\/itm\/\d+$/.test(address.pathname)) return null;
    const controls = document.querySelectorAll(".x-sku button.listbox-button__control[aria-controls]");
    if (!controls.length) return null;

    const model = ebayVariationModel();
    const selection = selectedEbayVariation(controls, model);
    const browserIds = address.searchParams.getAll("var");
    if (selection?.id === String(model?.selectedVariationId) && browserIds.length === 1 && browserIds[0] === selection.id) {
      return null;
    }

    // An unresolved selection can still save the listing, with no variant fields.
    address.searchParams.delete("var");
    const product = { name: document.querySelector("h1")?.textContent, merchant: "eBay" };
    if (selection) {
      address.searchParams.set("var", selection.id);
      const variation = model.variationsMap?.[selection.id];
      const price = variation?.binModel?.price?.value;
      if (Number.isFinite(price?.value) && price.value >= 0 && /^[A-Z]{3}$/.test(price.currency)) {
        product.price = price.value;
        product.priceCurrency = price.currency;
      }
      const outOfStock = variation?.quantity?.outOfStock;
      if (typeof outOfStock === "boolean") product.availability = outOfStock ? "Out of stock" : "In stock";
      if (selection.pictureIndex !== undefined) {
        const images = document.querySelectorAll(".x-photos-min-view .ux-image-carousel .ux-image-carousel-item.image img");
        product.heroImage = extractProductImageValue(images[selection.pictureIndex]?.getAttribute("data-zoom-src"));
      }
    }
    const candidate = buildProductCandidate(product, address.href);
    return candidate ? [candidate] : [];
  }

  function buildProductCandidate(product, address) {
    const name = collapsed(product?.name);
    if (!name || !address || !isWebAddress(address)) return null;
    const merchant = collapsed(product.merchant) || hostDetail(address);
    const formattedPrice = formatProductPrice(product.price, product.priceCurrency, product.highPrice);
    const hasStructured = Boolean(formattedPrice || product.brand || product.author || product.format || product.availability || product.sku || product.description);
    const kind = (product.heroImage || hasStructured) ? "post" : "link";
    const detail = shortened([formattedPrice, product.brand || merchant].filter(Boolean).join(" · ") || hostDetail(address), 28);
    const title = (formattedPrice && !name.includes(formattedPrice) ? `${name} — ${formattedPrice}` : name).slice(0, 300);

    const summaryLines = [name];
    if (product.brand) summaryLines.push(`Brand: ${product.brand}`);
    if (product.author) summaryLines.push(`Author: ${product.author}`);
    if (product.format) summaryLines.push(`Format: ${product.format}`);
    if (formattedPrice) summaryLines.push(`Price: ${formattedPrice}`);
    if (product.availability) summaryLines.push(`Availability: ${product.availability}`);
    if (merchant) summaryLines.push(`Store: ${merchant}`);
    if (product.sku) summaryLines.push(`SKU: ${product.sku}`);
    if (product.description) {
      summaryLines.push("");
      summaryLines.push(product.description.slice(0, 2000));
    }
    const text = summaryLines.join("\n").slice(0, MAXIMUM_LIVE_ARTICLE_LENGTH);

    const currency = collapsed(product.priceCurrency)?.toUpperCase().slice(0, 16) || "";
    const rawSnapshot = {
      price: formattedPrice || collapsed(product.price),
      currency,
      brand: collapsed(product.brand),
      merchant,
      sku: collapsed(product.sku),
      availability: collapsed(product.availability),
    };
    const structuredProduct = {};
    for (const [key, limit] of PRODUCT_FIELD_LIMITS) {
      const value = rawSnapshot[key];
      if (value) structuredProduct[key] = value.slice(0, limit);
    }

    return {
      family: "posts-and-cards",
      kind,
      source: "site",
      site: "product",
      label: "Product",
      detail,
      address,
      title,
      media: isWebAddress(product.heroImage) ? [{ kind: "image", address: product.heroImage }] : [],
      text,
      ...(Object.keys(structuredProduct).length > 0 ? { product: structuredProduct } : {}),
    };
  }

  function mergeProductSignals(primary, og, amazon, currentCanonical, canonicalLinkHref) {
    const validCanonicalLinkRaw = validCanonicalLinkRawURL(currentCanonical, canonicalLinkHref);
    const canonicalLinkRef = validCanonicalLinkRaw ? canonicalizeProductURL(validCanonicalLinkRaw) : null;
    const primaryListingConflict = Boolean(
      primary.hasListingConflict ||
      (primary.url && (
        !isAllowedPageProductURL(primary.url, location.href) ||
        isConflictingSameOriginListing(classifyProductURLRelation(primary.url, currentCanonical))
      )),
    );
    const primaryListing = primaryListingConflict ? {} : primary;
    const primaryRefs = Array.from(new Set(
      [primaryListing.url, primaryListing.pageIdentityURL, primaryListing.offerURL]
        .filter((raw) => raw && isAllowedPageProductURL(raw, location.href))
        .map((raw) => canonicalizeProductURL(raw))
        .filter(Boolean),
    ));
    const ogHasAnchoredPage = Boolean(canonicalLinkRef || primaryRefs.length > 0);
    const ogAllowedRefs = [currentCanonical, canonicalLinkRef, ...primaryRefs].filter(Boolean);
    const ogPathMismatch = Boolean(
      og.url &&
      ogHasAnchoredPage &&
      isAllowedPageProductURL(og.url, location.href) &&
      !ogAllowedRefs.some((ref) => {
        const rel = classifyProductURLRelation(og.url, ref);
        return Boolean(rel && rel.sameOrigin && rel.samePath && !isConflictingSameOriginListing(rel));
      }),
    );
    const ogListingConflict = Boolean(
      og.url && (
        !isAllowedPageProductURL(og.url, location.href) ||
        isConflictingSameOriginListing(classifyProductURLRelation(og.url, currentCanonical)) ||
        ogPathMismatch
      ),
    );
    const pageCanonical = (validCanonicalLinkRaw && isCanonicalReferenceURL(validCanonicalLinkRaw, currentCanonical))
      ? (canonicalLinkRef ? applyBrowserVariantParams(canonicalLinkRef, currentCanonical) : null)
      : null;
    const primaryVariantConflict = Boolean(
      primary.hasVariantConflict ||
      (primary.url && hasConflictingVariantParam(primary.url, currentCanonical)) ||
      (primary.url && pageCanonical && hasConflictingVariantParam(primary.url, pageCanonical)) ||
      (!primary.explicitURL && primary.pageIdentityURL && hasConflictingVariantParam(primary.pageIdentityURL, currentCanonical)) ||
      (!primary.explicitURL && primary.pageIdentityURL && pageCanonical && hasConflictingVariantParam(primary.pageIdentityURL, pageCanonical)),
    );
    const primarySource = (primaryListingConflict || primaryVariantConflict) ? {} : primary;
    const ogVariantCheckRefs = [
      currentCanonical,
      pageCanonical,
      primarySource.url,
      primarySource.pageIdentityURL,
      primarySource.offerURL,
    ].filter((raw) => raw && isAllowedPageProductURL(raw, location.href));
    const ogVariantConflict = Boolean(
      og.url && ogVariantCheckRefs.some((ref) => hasConflictingVariantParam(og.url, ref)),
    );
    const ogListing = ogListingConflict ? {} : og;
    const ogSource = (ogListingConflict || ogVariantConflict) ? {} : og;
    const hasPrimaryPrice = hasUsablePriceValue(primarySource.price);
    const canBorrowOgCurrency = Boolean(
      hasPrimaryPrice &&
      !primarySource.priceCurrency &&
      ogSource.priceCurrency &&
      currencySymbolMatchesPriceText(primarySource.price, ogSource.priceCurrency) &&
      (!hasUsablePriceValue(primarySource.highPrice) || currencySymbolMatchesPriceText(primarySource.highPrice, ogSource.priceCurrency)) &&
      (!hasUsablePriceValue(ogSource.price) || samePriceValue(ogSource.price, primarySource.price)),
    );
    const mergedPrice = hasPrimaryPrice ? primarySource.price : ((ogSource.price || undefined) ?? amazon?.price);
    const mergedHighPrice = hasPrimaryPrice ? primarySource.highPrice : undefined;
    const mergedPriceCurrency = hasPrimaryPrice
      ? (primarySource.priceCurrency || (canBorrowOgCurrency ? ogSource.priceCurrency : ""))
      : (hasUsablePriceValue(ogSource.price) ? (ogSource.priceCurrency || "") : "");
    const merged = {
      name: primarySource.name || ogSource.name || primaryListing.name || ogListing.name || collapsed(document.title),
      brand: primarySource.brand || ogSource.brand || primaryListing.brand || ogListing.brand || amazon?.brand || "",
      price: mergedPrice,
      highPrice: mergedHighPrice,
      priceCurrency: mergedPriceCurrency,
      availability: primarySource.availability || amazon?.availability || "",
      sku: primarySource.sku || "",
      heroImage: primarySource.heroImage || ogSource.heroImage || amazon?.heroImage || null,
      description: primarySource.description || ogSource.description || primaryListing.description || ogListing.description || "",
      merchant: ogListing.merchant || amazon?.merchant || "",
    };
    return { merged, primaryListing, primarySource, ogSource, canonicalLinkRef, pageCanonical };
  }

  function resolveCanonicalProductAddress({
    currentCanonical,
    canonicalHref,
    canonicalLinkRef,
    pageCanonical,
    primaryListing,
    primarySource,
    ogSource,
  }) {
    const shouldPreferCanonicalOverPrimaryURL = (() => {
      if (!primaryListing.url || !canonicalHref) return false;
      if (!isAllowedPageProductURL(primaryListing.url, location.href) || !isAllowedPageProductURL(canonicalHref, location.href)) {
        return false;
      }
      const primaryRel = classifyProductURLRelation(primaryListing.url, currentCanonical);
      if (!primaryRel || !primaryRel.sameOrigin || !primaryRel.samePath || isConflictingSameOriginListing(primaryRel)) {
        return false;
      }
      const canonicalRel = classifyProductURLRelation(canonicalHref, currentCanonical);
      if (
        !canonicalRel ||
        !canonicalRel.sameOrigin ||
        canonicalRel.samePath ||
        isConflictingSameOriginListing(canonicalRel) ||
        canonicalRel.variantRelation === "conflict"
      ) {
        return false;
      }
      const canonicalVsPrimaryRel = classifyProductURLRelation(canonicalHref, primaryListing.url);
      if (
        !canonicalVsPrimaryRel ||
        isConflictingSameOriginListing(canonicalVsPrimaryRel) ||
        canonicalVsPrimaryRel.variantRelation === "conflict"
      ) {
        return false;
      }
      if (!addsMissingVariantParam(canonicalHref, primaryListing.url)) return false;
      const primaryParsed = parseURL(canonicalizeProductURL(primaryListing.url) ?? primaryListing.url, document.baseURI);
      const canonicalParsed = parseURL(canonicalizeProductURL(canonicalHref) ?? canonicalHref, document.baseURI);
      if (!primaryParsed || !canonicalParsed) return false;
      const primaryHash = hashRouteOf(primaryParsed);
      if (primaryHash && hashRouteOf(canonicalParsed) !== primaryHash) return false;
      const canonicalNonVariants = analyzeProductURLParams(canonicalParsed).nonVariantsSorted;
      for (const key of analyzeProductURLParams(primaryParsed).nonVariantsSorted.keys()) {
        if (!canonicalNonVariants.has(key)) return false;
      }
      return true;
    })();
    const candidateRawURL = [
      shouldPreferCanonicalOverPrimaryURL ? canonicalHref : primaryListing.url,
      shouldPreferCanonicalOverPrimaryURL ? primaryListing.url : canonicalHref,
      primaryListing.pageIdentityURL && isCanonicalPathAlias(primaryListing.pageIdentityURL, currentCanonical)
        ? primaryListing.pageIdentityURL
        : null,
      ogSource.url,
      primaryListing.pageIdentityURL,
    ].find((raw) => {
      if (!raw || !isAllowedPageProductURL(raw, location.href)) return false;
      const rel = classifyProductURLRelation(raw, currentCanonical);
      if (!rel || isConflictingSameOriginListing(rel)) return false;
      if (!rel.samePath && rel.variantRelation === "conflict") return false;
      if (pageCanonical && hasConflictingVariantParam(raw, pageCanonical)) return false;
      return true;
    });
    let address = (candidateRawURL ? canonicalizeProductURL(candidateRawURL) : null) ?? currentCanonical;
    const currentParsed = parseURL(currentCanonical);
    const addressParsed = parseURL(address);
    const addressRelation = candidateRawURL ? classifyProductURLRelation(address, currentCanonical) : null;
    if (
      candidateRawURL &&
      addressParsed &&
      currentParsed &&
      addressRelation &&
      addressRelation.sameOrigin &&
      addressRelation.samePath &&
      !isConflictingSameOriginListing(addressRelation)
    ) {
      const rebuilt = new URL(`${addressParsed.origin}${addressParsed.pathname}`);
      const incrementPairCount = (map, key, value) => {
        let valueCounts = map.get(key);
        if (!valueCounts) {
          valueCounts = new Map();
          map.set(key, valueCounts);
        }
        valueCounts.set(value, (valueCounts.get(value) ?? 0) + 1);
      };
      const consumePairCount = (map, key, value) => {
        const valueCounts = map.get(key);
        if (!valueCounts) return false;
        const available = valueCounts.get(value) ?? 0;
        if (available <= 0) return false;
        valueCounts.set(value, available - 1);
        return true;
      };
      const remainingCurrentCounts = new Map();
      for (const [key, value] of currentParsed.searchParams.entries()) {
        if (VARIANT_QUERY_PARAMS.includes(key.toLowerCase())) continue;
        incrementPairCount(remainingCurrentCounts, key, value);
      }
      const confirmedCounts = new Map();
      const confirmParamsFrom = (sourceParsed) => {
        if (!sourceParsed) return;
        const unmatchedPairs = [];
        for (const [key, value] of sourceParsed.searchParams.entries()) {
          if (VARIANT_QUERY_PARAMS.includes(key.toLowerCase())) continue;
          if (consumePairCount(remainingCurrentCounts, key, value)) {
            incrementPairCount(confirmedCounts, key, value);
          } else {
            unmatchedPairs.push([key, value]);
          }
        }
        for (const [key, value] of unmatchedPairs) {
          const lowerKey = key.toLowerCase();
          for (const currentKey of remainingCurrentCounts.keys()) {
            if (currentKey.toLowerCase() !== lowerKey) continue;
            if (consumePairCount(remainingCurrentCounts, currentKey, value)) {
              incrementPairCount(confirmedCounts, currentKey, value);
              break;
            }
          }
        }
      };
      confirmParamsFrom(addressParsed);
      if (primarySource.offerURL && isAllowedPageProductURL(primarySource.offerURL, location.href)) {
        const offerCanonical = canonicalizeProductURL(primarySource.offerURL);
        const offerParsed = offerCanonical ? parseURL(offerCanonical) : null;
        const offerRelation = offerCanonical ? classifyProductURLRelation(offerCanonical, currentCanonical) : null;
        if (
          offerParsed &&
          offerRelation &&
          offerRelation.sameOrigin &&
          offerRelation.samePath &&
          !isConflictingSameOriginListing(offerRelation)
        ) {
          confirmParamsFrom(offerParsed);
        }
      }
      for (const rawConfirmRef of [canonicalLinkRef, pageCanonical, primarySource.url, primarySource.pageIdentityURL]) {
        if (!rawConfirmRef || !isAllowedPageProductURL(rawConfirmRef, location.href)) continue;
        const confirmCanonical = canonicalizeProductURL(rawConfirmRef);
        const confirmParsed = confirmCanonical ? parseURL(confirmCanonical) : null;
        const confirmRelation = confirmCanonical ? classifyProductURLRelation(confirmCanonical, currentCanonical) : null;
        const confirmAddressRelation = confirmCanonical ? classifyProductURLRelation(confirmCanonical, address) : null;
        if (
          confirmParsed &&
          confirmRelation &&
          confirmRelation.sameOrigin &&
          confirmRelation.samePath &&
          !isConflictingSameOriginListing(confirmRelation) &&
          confirmRelation.variantRelation !== "conflict" &&
          confirmAddressRelation &&
          confirmAddressRelation.sameOrigin &&
          !isConflictingSameOriginListing(confirmAddressRelation) &&
          confirmAddressRelation.variantRelation !== "conflict"
        ) {
          confirmParamsFrom(confirmParsed);
        }
      }
      for (const [key, value] of currentParsed.searchParams.entries()) {
        if (VARIANT_QUERY_PARAMS.includes(key.toLowerCase())) continue;
        if (consumePairCount(confirmedCounts, key, value)) {
          rebuilt.searchParams.append(key, value);
        }
      }
      const currentVariantEntries = variantEntriesOf(currentParsed);
      const emittedVariantKeys = new Set(currentVariantEntries.map(([, lower]) => lower));
      for (const [key, , currentValue] of currentVariantEntries) {
        rebuilt.searchParams.append(key, currentValue);
      }
      const appendMissingVariantEntries = (sourceParsed) => {
        if (!sourceParsed) return;
        const addedKeys = [];
        for (const [key, lower, value] of variantEntriesOf(sourceParsed)) {
          if (emittedVariantKeys.has(lower)) continue;
          rebuilt.searchParams.append(key, value);
          addedKeys.push(lower);
        }
        for (const lower of addedKeys) {
          emittedVariantKeys.add(lower);
        }
      };
      if (addressRelation.variantRelation !== "conflict") {
        appendMissingVariantEntries(addressParsed);
      }
      for (const primarySourceVariantURL of [primarySource.url, primarySource.pageIdentityURL]) {
        if (!primarySourceVariantURL || !isAllowedPageProductURL(primarySourceVariantURL, location.href)) continue;
        const primarySourceCanonical = canonicalizeProductURL(primarySourceVariantURL);
        const primarySourceParsed = primarySourceCanonical ? parseURL(primarySourceCanonical) : null;
        const primarySourceAddressRel = primarySourceCanonical
          ? classifyProductURLRelation(primarySourceCanonical, address)
          : null;
        if (
          primarySourceParsed &&
          primarySourceAddressRel &&
          primarySourceAddressRel.sameOrigin &&
          !isConflictingSameOriginListing(primarySourceAddressRel) &&
          primarySourceAddressRel.variantRelation !== "conflict"
        ) {
          appendMissingVariantEntries(primarySourceParsed);
        }
      }
      if (pageCanonical) {
        const pageCanonicalParsed = parseURL(pageCanonical);
        const pageCanonicalAddressRel = classifyProductURLRelation(pageCanonical, address);
        if (
          pageCanonicalParsed &&
          pageCanonicalAddressRel &&
          pageCanonicalAddressRel.sameOrigin &&
          !isConflictingSameOriginListing(pageCanonicalAddressRel) &&
          pageCanonicalAddressRel.variantRelation !== "conflict"
        ) {
          appendMissingVariantEntries(pageCanonicalParsed);
        }
      }
      if (currentParsed.hash.startsWith("#/") || currentParsed.hash.startsWith("#!/")) {
        rebuilt.hash = currentParsed.hash;
      }
      address = canonicalizeProductURL(rebuilt.href, true) ?? currentCanonical;
    } else if (
      candidateRawURL &&
      addressRelation &&
      addressRelation.sameOrigin &&
      !addressRelation.samePath &&
      !isConflictingSameOriginListing(addressRelation) &&
      addressRelation.variantRelation !== "conflict"
    ) {
      address = applyBrowserVariantParams(address, currentCanonical);
      if (pageCanonical) {
        const pageCanonicalAddressRel = classifyProductURLRelation(pageCanonical, address);
        if (
          pageCanonicalAddressRel &&
          pageCanonicalAddressRel.sameOrigin &&
          !isConflictingSameOriginListing(pageCanonicalAddressRel) &&
          pageCanonicalAddressRel.variantRelation !== "conflict"
        ) {
          address = applyBrowserVariantParams(address, pageCanonical);
        }
      }
      for (const primarySourceVariantURL of [primarySource.url, primarySource.pageIdentityURL]) {
        if (!primarySourceVariantURL || !isAllowedPageProductURL(primarySourceVariantURL, location.href)) continue;
        const primarySourceCanonical = canonicalizeProductURL(primarySourceVariantURL);
        const primarySourceAddressRel = primarySourceCanonical
          ? classifyProductURLRelation(primarySourceCanonical, address)
          : null;
        if (
          primarySourceCanonical &&
          primarySourceAddressRel &&
          primarySourceAddressRel.sameOrigin &&
          !isConflictingSameOriginListing(primarySourceAddressRel) &&
          primarySourceAddressRel.variantRelation !== "conflict"
        ) {
          address = applyBrowserVariantParams(address, primarySourceCanonical);
        }
      }
    }
    return address;
  }

  /** Recognizes products from hovered cards, storefront metadata, and retail DOM with zero host permissions. */
  function productCandidatesAt(path, matchElements = createElementMatcher()) {
    const currentCanonical = canonicalizeProductURL(location.href);
    if (!currentCanonical) return [];

    // 1. Hovered Microdata product card linking to another product page.
    const hoveredCard = path.find((node) => isProductMicrodataElement(node));
    let cachedScopes = null;
    const getMicrodataScopes = () => {
      return (cachedScopes ??= matchElements(document.body ?? document.documentElement, isProductMicrodataElement, 32_768, 32));
    };
    if (hoveredCard) {
      const cardData = extractMicrodataProduct(hoveredCard, matchElements, { isCard: true });
      const cardURL = cardData?.url ? canonicalizeProductURL(cardData.url) : null;
      if (cardURL && (cardURL !== currentCanonical || getMicrodataScopes().length > 1)) {
        const candidate = buildProductCandidate(cardData, cardURL);
        if (candidate) return [candidate];
      }
    }

    const ebayCard = ebaySearchCardCandidate(path);
    if (ebayCard) return [ebayCard];
    const ebay = ebayVariationCandidates(currentCanonical);
    if (ebay) return ebay;
    const bellroy = bellroyProductCandidate(currentCanonical);
    if (bellroy) return [bellroy];
    const amazonDom = extractAmazonDomProduct(currentCanonical);
    if (amazonDom?.isKindle) {
      const kindle = buildProductCandidate(amazonDom, currentCanonical);
      return kindle ? [kindle] : [];
    }

    // 2. Page-level JSON-LD, Microdata, OpenGraph, and Amazon DOM signals.
    const canonicalLinkHref = document.querySelector("link[rel='canonical']")?.getAttribute("href");
    const { product: jsonLd, sawItemList } = extractJsonLdProduct(currentCanonical, canonicalLinkHref);
    let microdata = null;
    if (!jsonLd) {
      const microdataScopes = getMicrodataScopes();
      for (const scope of microdataScopes) {
        const parsed = extractMicrodataProduct(scope, matchElements);
        const scopedURL = parsed?.url ? canonicalizeProductURL(parsed.url) : null;
        if (!scopedURL) {
          if (microdataScopes.length === 1 && !sawItemList) microdata = parsed;
          break;
        }
        if (scopedURL === currentCanonical) {
          microdata = parsed;
          break;
        }
      }
    }
    const og = extractOpenGraphProduct();
    const amazon = (!jsonLd && !microdata) ? amazonDom : null;

    if (!jsonLd && !microdata && !og.hasSignal && !amazon) return [];

    const primary = jsonLd ?? microdata ?? amazon ?? {};
    const { merged, primaryListing, primarySource, ogSource, canonicalLinkRef, pageCanonical } =
      mergeProductSignals(primary, og, amazon, currentCanonical, canonicalLinkHref);
    const address = resolveCanonicalProductAddress({
      currentCanonical,
      canonicalHref: canonicalLinkHref,
      canonicalLinkRef,
      pageCanonical,
      primaryListing,
      primarySource,
      ogSource,
    });

    const candidate = buildProductCandidate(merged, address);
    return candidate ? [candidate] : [];
  }

  globalThis.universalLikeButtonCaptureProduct = {
    canonicalizeProductURL,
    formatProductPrice,
    productCandidatesAt,
  };
})();
