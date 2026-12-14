// Карточка VK получает запись до загрузки DOM. Сохраняем только выбранный трек
// из ответа страницы, не запрашивая доступ к cookies или заголовкам запроса.
(() => {
    if (window !== window.top || location.origin !== 'https://vk.ru') return;
    const target = /^\/audio(-?\d+)_(\d+)(?:_[a-zA-Z0-9]+)?\/?$/.exec(location.pathname);
    if (!target) return;

    const original = window.fetch;
    async function readTrack(response) {
        if (!response.url) return;
        const url = new URL(response.url);
        if (!['https://web.api.vk.ru', 'https://web.api.vk.com'].includes(url.origin) ||
            url.pathname !== '/method/audio.getById') return;
        const {response: data} = await response.clone().json();
        const items = data?.items ?? data;
        if (!Array.isArray(items)) return;
        const track = items.find(item => String(item?.owner_id) === target[1] &&
            String(item?.id) === target[2] && (item.url?.startsWith('https://') || item.content_restricted === 1));
        if (!track) return;
        const {owner_id, id, title, artist, duration} = track;
        window.__waloneVKTrack = track.content_restricted === 1 && !track.url
            ? {owner_id, id, restricted: true}
            : {owner_id, id, title, artist, duration, url: track.url};
        if (window.fetch === fetchTrack) window.fetch = original;
    }
    async function fetchTrack(...args) {
        const response = await original.apply(this, args);
        readTrack(response).catch(() => {});
        return response;
    }
    window.fetch = fetchTrack;
})();
