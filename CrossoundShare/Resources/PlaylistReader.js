/* Safari runs this only after the user selects Crossound in the share sheet.
 * Read rendered text and public link shapes from the selected page, never media,
 * browser storage, hidden state, cookies, credentials, or network APIs. */
function extractCrossoundPlaylist(doc, loc, win) {
    const origin = "https://music.yandex.ru";
    if (loc.origin !== origin || !/^\/(?:playlists\/(?:lk\.)?[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|users\/[A-Za-z0-9][A-Za-z0-9._-]{0,127}\/playlists\/\d{1,19}|album\/\d{1,19})\/?$/i.test(loc.pathname)) {
        return null;
    }
    const canonical = origin + loc.pathname.replace(/\/$/, "");
    const clean = (text) => (text || "").trim().replace(/\s+/gu, " ");
    function shown(el) {
        if (!el || el.closest("nav,footer,aside,[hidden],[aria-hidden='true'],[inert]")) return false;
        if (!el.getClientRects().length) return false;
        for (let x = el; x && x.nodeType === 1; x = x.parentElement) {
            const style = win.getComputedStyle(x);
            if (style.display === "none" || style.visibility !== "visible" || style.opacity === "0") return false;
        }
        return true;
    }
    function route(anchor, kind) {
        try {
            const href = new URL(anchor.getAttribute("href"), origin);
            if (href.origin !== origin || href.username || href.password) return false;
            return kind === "track"
                ? /^\/(?:album\/\d+\/)?track\/\d+\/?$/.test(href.pathname)
                : /^\/artist\/\d+\/?$/.test(href.pathname);
        } catch { return false; }
    }
    const roots = Array.from(doc.querySelectorAll("main,[role='main']")).filter(shown);
    const root = roots.find(r => r.querySelector("h1,[role='heading'][aria-level='1']"));
    if (!root) return null;
    const heading = Array.from(root.querySelectorAll("h1,[role='heading'][aria-level='1']")).find(shown);
    const title = clean(heading && heading.innerText);
    if (!title || title.length > 256) return null;
    const anchors = Array.from(root.querySelectorAll("a[href]"));
    const titles = anchors.filter(a => route(a,"track") && shown(a) && clean(a.innerText));
    const tracks = [], seen = new Set();
    let budget = 0;
    for (const track of titles) {
        const name = clean(track.innerText);
        if (!name || name.length > 512) continue;
        // Ascend only to a small row with one distinct track title and linked
        // performers. Never join separate sibling rows or guess unlinked text.
        let row = track.parentElement;
        for (let depth = 0; row && row !== root && depth < 8; depth++, row = row.parentElement) {
            const links = Array.from(row.querySelectorAll("a[href]"));
            if (links.length > 30) break;
            const rowTitles = links.filter(a => route(a,"track") && shown(a) && clean(a.innerText));
            if (rowTitles.length !== 1 || rowTitles[0] !== track) break;
            const artists = Array.from(new Set(links.filter(a => route(a,"artist") && shown(a)).map(a => clean(a.innerText)).filter(Boolean)));
            if (!artists.length) continue;
            const artist = artists.join(", ");
            if (artist.length > 512) break;
            const key = artist.toLocaleLowerCase() + "\u001f" + name.toLocaleLowerCase();
            if (!seen.has(key)) {
                budget += new TextEncoder().encode(artist + name).length;
                if (tracks.length >= 1000 || budget > 250 * 1024) return {url:canonical,title,tracks};
                seen.add(key);
                tracks.push({artist,title:name});
            }
            break;
        }
    }
    return tracks.length ? {url:canonical,title,tracks} : null;
}
var ExtensionPreprocessingJS = {
    run: function(args) {
        try {
            const payload = extractCrossoundPlaylist(document, location, window);
            args.completionFunction(payload ? {payload: JSON.stringify(payload)} : {error: "noVisibleRows"});
        } catch {
            args.completionFunction({error: "noVisibleRows"});
        }
    }
};
if (typeof module !== "undefined" && module.exports) module.exports = {extractCrossoundPlaylist};
