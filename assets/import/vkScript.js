// Список плейлистов «Моей музыки» VK со страницы мобильного сайта.
// Треки и адреса аудио читают catalogScript.js и resolveScript.js.
(() => {
  if (window !== window.top || window.__waloneVK) return;
  const page = 'https://m.vk.ru/audio?block=my_playlists';
  const signedIn = () =>
    Number(window.vk?.id || (document.cookie.match(/(?:^|;\s*)remixmid=(\d+)/) || [])[1]) > 0;
  // Поиск повторяет запрос страницы. Токен остаётся внутри неё.
  const pageFetch = window.fetch;
  let api = null;
  window.fetch = function (input, init) {
    try {
      const url = new URL(typeof input === 'string' ? input : input.url, location.href);
      const token = typeof init?.body === 'string' && new URLSearchParams(init.body).get('access_token');
      if (/^web\.api\.vk\.(ru|com)$/.test(url.hostname) && url.pathname.startsWith('/method/') && token) api = {url, token};
    } catch (_) { /* Чужой формат запроса не мешает странице. */ }
    return pageFetch.apply(this, arguments);
  };
  const wait = ms => new Promise(resolve => setTimeout(resolve, ms));

  window.__waloneVK = {
    state() {
      if (!/^(m\.|www\.)?vk\.(ru|com)$/.test(location.hostname) || document.readyState !== 'complete') return null;
      if (!signedIn()) return 'login';
      if (location.hostname === 'm.vk.ru' && location.search.includes('block=my_playlists')) return 'ready';
      location.href = page;
      return null;
    },
    async library() {
      const found = new Map();
      // Страница дорисовывает список при прокрутке.
      for (let quiet = 0, step = 0; quiet < 6 && step < 200; step++) {
        const before = found.size;
        for (const link of document.querySelectorAll('a[href*="/music/playlist/"], a[href*="/music/album/"]')) {
          const id = /\/music\/(?:playlist|album)\/(-?\d+_\d+(?:_[A-Za-z0-9]+)?)/.exec(link.getAttribute('href'))?.[1];
          const name = link.innerText.split('\n').map(line => line.trim()).find(Boolean);
          if (id && name && !found.has(id)) found.set(id, {uri: `vk:playlist:${id}`, name});
        }
        quiet = found.size === before ? quiet + 1 : 0;
        window.scrollTo(0, document.documentElement.scrollHeight);
        await wait(300);
      }
      return [...found.values()];
    },
    async search(query) {
      for (let step = 0; !api && step < 60; step++) await wait(250);
      if (!api) throw new Error('changed');
      const response = await pageFetch(`${api.url.origin}/method/catalog.getAudioSearch${api.url.search}`, {
        method: 'POST', signal: AbortSignal.timeout(20000),
        body: new URLSearchParams({query, need_blocks: '1', access_token: api.token}),
      });
      if (!response.ok) throw new Error('network');
      const {response: found, error} = await response.json();
      if (error) throw new Error({5: 'login', 6: 'limit', 9: 'limit', 14: 'limit', 29: 'limit'}[error.error_code] || 'changed');
      return (found?.audios || []).filter(track => track.url).map(track => ({
        id: `${track.owner_id}_${track.id}`,
        title: track.subtitle ? `${track.title} (${track.subtitle})` : track.title,
        artist: track.artist, duration: track.duration, url: track.url}));
    },
  };
})();
