// Читает медиатеку теми же запросами, что и веб-плеер Spotify.
// Токены остаются внутри страницы: наружу выходят только названия и ID.
(() => {
  if (location.hostname !== 'open.spotify.com' || window.__waloneSpotify) return;
  const pageFetch = window.fetch;
  const hashes = {};
  let base = null;

  window.fetch = function (input, init) {
    const result = pageFetch.apply(this, arguments);
    try {
      const url = typeof input === 'string' ? input : input.url;
      if (new URL(url).hostname === 'api-partner.spotify.com' && typeof init?.body === 'string') {
        const {operationName, variables, extensions} = JSON.parse(init.body);
        const hash = extensions?.persistedQuery?.sha256Hash;
        if (operationName && hash) hashes[operationName] = hash;
        // Список медиатеки страница запрашивает только после входа.
        if (operationName === 'libraryV3') {
          result.then(r => { if (r.ok) base = {url, init, variables}; }, () => {});
        }
      }
    } catch (_) { /* Чужой формат запроса не мешает странице. */ }
    return result;
  };

  const hashOf = async name => {
    if (hashes[name]) return hashes[name];
    const scripts = performance.getEntriesByType('resource').map(r => r.name)
      .filter(n => /^https:\/\/open\.spotifycdn\.com\/.*\/web-player\.\w+\.js$/.test(n));
    for (const url of scripts) {
      const text = await (await pageFetch(url)).text();
      for (const m of text.matchAll(/"(\w+)","query","([0-9a-f]{64})"/g)) hashes[m[1]] ??= m[2];
    }
    if (!hashes[name]) throw new Error('changed');
    return hashes[name];
  };

  const call = async (operationName, variables) => {
    const body = JSON.stringify({
      variables, operationName,
      extensions: {persistedQuery: {version: 1, sha256Hash: await hashOf(operationName)}},
    });
    const response = await pageFetch(base.url, {...base.init, signal: undefined, body});
    if (response.status === 401) throw new Error('login');
    if (response.status === 429) throw new Error('limit');
    if (!response.ok) throw new Error('network');
    const {data} = await response.json();
    if (!data) throw new Error('changed');
    return data;
  };

  const all = async (limit, page) => {
    const items = [];
    for (;;) {
      const next = await page({offset: items.length, limit});
      if (!Array.isArray(next?.items) || !Number.isInteger(next.totalCount)) throw new Error('changed');
      items.push(...next.items);
      if (items.length >= next.totalCount) return items;
      // Неполный список нельзя принять за полный: удалённое вернулось бы.
      if (!next.items.length) throw new Error('incomplete');
    }
  };

  const track = (data, uri) => ({
    id: /^spotify:track:([A-Za-z0-9]{22})$/.exec(uri || data?.uri || '')?.[1],
    name: data?.name,
    artists: (data?.artists?.items || []).map(a => a?.profile?.name).filter(Boolean),
    duration: (data?.trackDuration || data?.duration)?.totalMilliseconds / 1000,
  });

  window.__waloneSpotify = {
    state: () => base ? 'ready' : document.querySelector('[data-testid="login-button"]') ? 'login' : 'loading',
    library: async () => (await all(50, async page => (await call('libraryV3', {
      ...base.variables, ...page, flatten: true, includeFoldersWhenFlattening: false,
    })).me?.libraryV3))
      .filter(i => i.item?.data?.__typename === 'Playlist')
      .map(i => ({uri: i.item._uri, name: i.item.data.name})),
    tracks: async uri => (uri === 'spotify:collection:tracks'
      ? (await all(50, async page => (await call('fetchLibraryTracks', page)).me?.library?.tracks))
        .map(i => track(i.track?.data, i.track?._uri))
      : (await all(100, async page => (await call('fetchPlaylistContents', {
        uri, ...page, includeEpisodeContentRatingsV2: true,
      })).playlistV2?.content)).map(i => track(i.itemV2?.data)))
      .filter(t => t.id && t.name && t.duration > 0),
  };
})();
