module sources.direct;

import catalog.app : CatalogApp;
import net.address : WebAddress;
import net.http : ErrorHandler;
import sources : FoundHandler, MissingHandler, Source, Sources;

final class DirectSource : Source
{
	bool canFind(const ref CatalogApp app) const
	{
		return fileUrl(app) !is null;
	}
	
	void findAppImage(const ref CatalogApp app, FoundHandler onFound, MissingHandler onMissing, ErrorHandler onError)
	{
		string url = fileUrl(app);
		
		onFound(url, WebAddress.parse(url).fileName);
	}
	
	private static string fileUrl(const ref CatalogApp app)
	{
		import std.algorithm : canFind;
		
		foreach (link; app.links)
		{
			if (link.url.canFind("://") && Sources.isAppImageForHost(WebAddress.parse(link.url).fileName))
			{
				return link.url;
			}
		}
		
		return null;
	}
}
