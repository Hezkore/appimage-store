module sources.releases;

import std.json : JSONValue, JSONType, parseJSON;

import catalog.app : CatalogApp;
import lang : Lang;
import net.address : WebAddress;
import net.http : ErrorHandler, Http;
import sources : FoundHandler, MissingHandler, Source, Sources;

struct Asset
{
	string name;
	string url;
}

alias AssetReader = Asset[] function(JSONValue release);

final class ReleaseSource : Source
{
	private string linkType;
	private string defaultSite;
	private string apiUrlFormat;
	private AssetReader readAssets;
	private bool isPathEncoded;
	
	/// linkType is the catalog's link type, and defaultSite the host of a link that gives only the project path.
	/// apiUrlFormat is the release list URL, with %s for the site and %s for the project path.
	this(string linkType, string defaultSite, string apiUrlFormat, AssetReader readAssets, bool isPathEncoded = false)
	{
		this.linkType = linkType;
		this.defaultSite = defaultSite;
		this.apiUrlFormat = apiUrlFormat;
		this.readAssets = readAssets;
		this.isPathEncoded = isPathEncoded;
	}
	
	bool canFind(const ref CatalogApp app) const
	{
		return app.linkUrl(linkType) !is null;
	}
	
	void findAppImage(const ref CatalogApp app, FoundHandler onFound, MissingHandler onMissing, ErrorHandler onError)
	{
		import std.format : format;
		import std.uri : encodeComponent;
		
		auto address = WebAddress.parse(app.linkUrl(linkType), defaultSite);
		string url = format(apiUrlFormat, address.site, isPathEncoded ? encodeComponent(address.project) : address.project);
		
		Http.get(url, (ubyte[] data) {
			Asset asset;
			
			try
			{
				if (!newestAppImage(data, asset))
				{
					onMissing("source.no_appimage");
					
					return;
				}
			}
			catch (Exception error)
			{
				onError(Lang.text("source.releases_unknown_format", error.msg));
				
				return;
			}
			onFound(asset.url, asset.name);
		}, (string error) { onError(Lang.text("source.releases_failed", error)); });
	}
	
	private bool newestAppImage(ubyte[] data, out Asset found)
	{
		auto releases = parseJSON(cast(const(char)[]) data);
		
		if (releases.type != JSONType.array)
		{
			return false;
		}
		foreach (isPreReleaseRound; [false, true])
		{
			foreach (release; releases.array)
			{
				if (isFlagged(release, "draft") || isPreRelease(release) != isPreReleaseRound)
				{
					continue;
				}
				foreach (asset; readAssets(release))
				{
					if (Sources.isAppImageForHost(asset.name))
					{
						found = asset;
						
						return true;
					}
				}
			}
		}
		
		return false;
	}
	
	/// Gitea marks a pre-release as such, and GitLab marks a release dated in the future as upcoming
	private static bool isPreRelease(JSONValue release)
	{
		return isFlagged(release, "prerelease") || isFlagged(release, "upcoming_release");
	}
	
	private static bool isFlagged(JSONValue release, string key)
	{
		auto flag = key in release;
		
		return flag !is null && flag.type == JSONType.true_;
	}
}

Asset[] readBrowserDownloadAssets(JSONValue release)
{
	Asset[] assets;
	
	if (auto list = "assets" in release)
	{
		foreach (asset; list.array)
		{
			assets ~= Asset(asset["name"].str, asset["browser_download_url"].str);
		}
	}
	
	return assets;
}
