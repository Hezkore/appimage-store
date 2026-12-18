module net.address;

import std.path : baseName;
import std.string : strip;

import gio.app_info : AppInfo;
import gio.async_result : AsyncResult;
import glib.types : UriFlags;
import glib.uri : Uri;
import gobject.object : ObjectWrap;

import lang : Lang;
import net.http : ErrorHandler;

/// The catalog's links come from anyone, and a link of another kind could start any program
void openWebPage(string url, ErrorHandler onError)
{
	if (!WebAddress.parse(url).isWeb)
	{
		onError(Lang.text("link.not_web", url));
		
		return;
	}
	AppInfo.launchDefaultForUriAsync(url, null, null, (ObjectWrap source, AsyncResult result) {
		try
		{
			AppInfo.launchDefaultForUriFinish(result);
		}
		catch (Exception error)
		{
			onError(Lang.text("link.open_failed", error.msg));
		}
	});
}

struct WebAddress
{
	string scheme;
	string host;
	/// Decoded, where an encoded slash counts as a real one
	string path;
	
	/// A bare path such as "owner/repo" lies on defaultSite. An address that does not parse is empty.
	static WebAddress parse(string url, string defaultSite = null)
	{
		import std.algorithm : canFind;
		
		if (!url.canFind("://"))
		{
			url = defaultSite ~ "/" ~ url;
		}
		try
		{
			auto uri = Uri.parse(url, UriFlags.None);
			
			return WebAddress(uri.getScheme(), uri.getHost(), uri.getPath());
		}
		catch (Exception)
		{
			return WebAddress.init;
		}
	}
	
	bool isWeb() const
	{
		return scheme == "http" || scheme == "https";
	}
	
	string site() const
	{
		return scheme ~ "://" ~ host;
	}
	
	string project() const
	{
		return path.strip("/");
	}
	
	string fileName() const
	{
		return baseName(path);
	}
}

unittest
{
	auto full = WebAddress.parse("https://gitlab.gnome.org/World/app/?tab=releases");
	assert(full.site == "https://gitlab.gnome.org");
	assert(full.project == "World/app");
	
	auto bare = WebAddress.parse("owner/repo", "https://github.com");
	assert(bare.host == "github.com");
	assert(bare.project == "owner/repo");
	
	assert(WebAddress.parse("https://example.com/files/My%20App-x86_64.AppImage?raw=1").fileName == "My App-x86_64.AppImage");
	assert(WebAddress.parse("https://example.com/a%2F..%2Fb.AppImage").fileName == "b.AppImage");
	assert(WebAddress.parse("not an address").host is null);
	assert(!WebAddress.parse("file:///usr/bin/sh").isWeb);
}
