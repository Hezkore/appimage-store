module catalog.news;

import core.time : hours;
import std.datetime.systime : SysTime;
import std.format : format;
import std.json : parseJSON;
import std.regex : ctRegex, matchFirst;

import lang : Lang;
import net.http : ErrorHandler, Http;

struct NewApp
{
	string id;
	SysTime addedAt;
}

alias NewAppsHandler = void delegate(NewApp[] apps);

final class News
{
	/// Each page holds 100 commits, about two days of the catalog. The API allows 60 requests an hour without a key.
	private enum pageCount = 2;
	private enum commitsUrl = "https://api.github.com/repos/AppImage/appimage.github.io/commits?path=data&per_page=100&page=%d";
	private enum freshFor = 1.hours;
	
	/// Calls onApps each time a page arrives or changes, and onError for the first failure only
	static void load(NewAppsHandler onApps, ErrorHandler onError)
	{
		auto load = new Load(onApps, onError);
		
		foreach (page; 0 .. pageCount)
		{
			load.fetchPage(page);
		}
	}
	
	private static final class Load
	{
		private NewApp[][pageCount] pages;
		private NewAppsHandler onApps;
		private ErrorHandler onError;
		private bool hasFailed;
		
		this(NewAppsHandler onApps, ErrorHandler onError)
		{
			this.onApps = onApps;
			this.onError = onError;
		}
		
		void fetchPage(size_t page)
		{
			Http.fetch(format(commitsUrl, page + 1), freshFor, (ubyte[] data) {
				try
				{
					pages[page] = readAdds(data);
				}
				catch (Exception error)
				{
					fail(Lang.text("catalog.news.unknown_format", error.msg));
					
					return;
				}
				onApps(merge(pages[]));
			}, &fail);
		}
		
		private void fail(string error)
		{
			if (!hasFailed)
			{
				hasFailed = true;
				onError(error);
			}
		}
	}
	
	private static NewApp[] readAdds(ubyte[] data)
	{
		enum addMessage = ctRegex!(`^Add (\S+)`);
		NewApp[] apps;
		
		foreach (commit; parseJSON(cast(const(char)[]) data).array)
		{
			auto details = commit["commit"];
			auto found = matchFirst(details["message"].str, addMessage);
			
			if (!found.empty)
			{
				apps ~= NewApp(found[1], SysTime.fromISOExtString(details["committer"]["date"].str).toLocalTime);
			}
		}
		
		return apps;
	}
	
	private static NewApp[] merge(NewApp[][] pages)
	{
		bool[string] seen;
		NewApp[] apps;
		
		foreach (page; pages)
		{
			foreach (app; page)
			{
				if (app.id !in seen)
				{
					seen[app.id] = true;
					apps ~= app;
				}
			}
		}
		
		return apps;
	}
}
