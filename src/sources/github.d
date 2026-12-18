/// Reads GitHub releases from the web pages, since the API allows only 60 requests an hour without an account
module sources.github;

import std.algorithm : canFind, min;
import std.regex : ctRegex, matchAll;

import catalog.app : CatalogApp;
import lang : Lang;
import net.address : WebAddress;
import net.http : ErrorHandler, Http;
import sources : FoundHandler, MissingHandler, Source, Sources;

final class GitHubSource : Source
{
	private enum site = "https://github.com";
	private enum searchedReleaseCount = 5;
	
	bool canFind(const ref CatalogApp app) const
	{
		return app.linkUrl("GitHub") !is null;
	}
	
	void findAppImage(const ref CatalogApp app, FoundHandler onFound, MissingHandler onMissing, ErrorHandler onError)
	{
		string project = site ~ "/" ~ WebAddress.parse(app.linkUrl("GitHub"), site).project;
		auto onFailed = (string error) { onError(Lang.text("source.releases_failed", error)); };
		
		Http.resolve(project ~ "/releases/latest", (string latest) {
			Http.get(project ~ "/releases.atom", (ubyte[] feed) {
				string[] tags = tagsOf(latest, cast(string) feed);
				
				if (!tags.length)
				{
					onMissing("source.no_releases");
					
					return;
				}
				searchReleases(project, tags, onFound, onMissing, onError);
			}, onFailed);
		}, onFailed);
	}
	
	private static void searchReleases(string project, string[] tags, FoundHandler onFound, MissingHandler onMissing,
		ErrorHandler onError)
	{
		if (!tags.length)
		{
			onMissing("source.no_recent_appimage");
			
			return;
		}
		Http.get(project ~ "/releases/expanded_assets/" ~ tags[0], (ubyte[] page) {
			enum download = ctRegex!(`href="(/[^"]+/releases/download/[^"]+)"`);
			
			foreach (link; matchAll(cast(string) page, download))
			{
				string name = WebAddress.parse(link[1], site).fileName;
				
				if (Sources.isAppImageForHost(name))
				{
					onFound(site ~ link[1], name);
					
					return;
				}
			}
			searchReleases(project, tags[1 .. $], onFound, onMissing, onError);
		}, (string error) { onError(Lang.text("source.release_files_failed", error)); });
	}
	
	/// Feed tags newer than the latest full release are pre-releases, and go last
	private static string[] tagsOf(string latest, string feed)
	{
		string[] tags = tagsIn(latest);
		string[] newer;
		bool isPastLatest = !tags.length;
		
		foreach (tag; tagsIn(feed))
		{
			if (tags.canFind(tag))
			{
				isPastLatest = true;
			}
			else if (isPastLatest)
			{
				tags ~= tag;
			}
			else
			{
				newer ~= tag;
			}
		}
		tags ~= newer;
		
		return tags[0 .. min(tags.length, searchedReleaseCount)];
	}
	
	private static string[] tagsIn(string text)
	{
		enum tagLink = ctRegex!(`/releases/tag/([^"\s]+)`);
		string[] tags;
		
		foreach (found; matchAll(text, tagLink))
		{
			if (!tags.canFind(found[1]))
			{
				tags ~= found[1].idup;
			}
		}
		
		return tags;
	}
}

unittest
{
	string feed = `<link href="https://github.com/o/r/releases/tag/v2.0-beta"/><link href="https://github.com/o/r/releases/tag/v1.0"/>`
		~ `<link href="https://github.com/o/r/releases/tag/v0.9"/>`;
	
	assert(GitHubSource.tagsOf("https://github.com/o/r/releases/tag/v1.0", feed) == ["v1.0", "v0.9", "v2.0-beta"]);
	assert(GitHubSource.tagsOf("https://github.com/o/r/releases", feed) == ["v2.0-beta", "v1.0", "v0.9"]);
}
