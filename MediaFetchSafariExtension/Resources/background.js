const supportedHosts = [
    "youtube.com",
    "youtu.be",
    "bilibili.com",
    "b23.tv",
    "threads.com",
    "threads.net"
];

const nativeApplicationID = "com.xiaoshui.MediaFetch";

function isSupportedURL(value) {
    try {
        const url = new URL(value);
        if (url.protocol !== "http:" && url.protocol !== "https:") {
            return false;
        }
        const host = url.hostname.toLowerCase();
        return supportedHosts.some((base) => host === base || host.endsWith("." + base));
    } catch (_) {
        return false;
    }
}

function localized(key, fallback) {
    try {
        const message = browser.i18n.getMessage(key);
        return message || fallback;
    } catch (_) {
        return fallback;
    }
}

async function flashBadge(text, title) {
    try {
        await browser.action.setBadgeText({ text });
        await browser.action.setTitle({ title });
    } catch (error) {
        console.error("MediaFetch: unable to update Safari action state", error);
    }
    setTimeout(() => {
        browser.action.setBadgeText({ text: "" }).catch(() => {});
        browser.action.setTitle({ title: localized("actionTitle", "Open in MediaFetch") }).catch(() => {});
    }, 2500);
}

browser.action.onClicked.addListener(async (tab) => {
    let url = tab && tab.url ? tab.url : "";

    if (!url) {
        try {
            const tabs = await browser.tabs.query({ active: true, currentWindow: true });
            url = tabs && tabs[0] && tabs[0].url ? tabs[0].url : "";
        } catch (error) {
            console.error("MediaFetch: unable to read the active tab", error);
        }
    }

    if (!isSupportedURL(url)) {
        await flashBadge("!", localized("unsupportedPage", "MediaFetch: this page is not supported"));
        return;
    }

    try {
        const response = await browser.runtime.sendNativeMessage(nativeApplicationID, {
            action: "open",
            url
        });

        if (response && response.ok === true) {
            await flashBadge("✓", localized("opened", "MediaFetch: opened"));
        } else {
            console.error("MediaFetch: native app did not open the URL", response);
            await flashBadge("!", localized("openFailed", "MediaFetch: could not open"));
        }
    } catch (error) {
        console.error("MediaFetch: failed to contact the native app", error);
        await flashBadge("!", localized("openFailed", "MediaFetch: could not open"));
    }
});
