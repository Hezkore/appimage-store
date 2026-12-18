module catalog.categories;

import std.algorithm : any, canFind;

import glib.key_file : KeyFile;
import glib.types : KeyFileFlags;

import catalog.app : CatalogApp;
import lang : Lang;

struct Category
{
	string name;
	string icon;
	string[] matches;
	
	string label() const
	{
		return Lang.text("category." ~ name);
	}
	
	bool contains(const ref CatalogApp app) const
	{
		return app.categories.any!(category => matches.canFind(category));
	}
}

final class Categories
{
	private static Category[] parsed;
	
	static const(Category)[] all()
	{
		if (parsed is null)
		{
			parsed = parse();
		}
		
		return parsed;
	}
	
	/// Others, such as the toolkit Qt, are no category to a reader
	static string[] labelsOf(const ref CatalogApp app)
	{
		string[] labels;
		
		foreach (category; all())
		{
			if (category.contains(app))
			{
				labels ~= category.label;
			}
		}
		
		return labels;
	}
	
	private static Category[] parse()
	{
		auto file = new KeyFile;
		Category[] categories;
		
		file.loadFromData(import("categories.ini"), KeyFileFlags.None);
		foreach (group; file.getGroups())
		{
			categories ~= Category(group, file.getString(group, "icon"), file.getStringList(group, "matches"));
		}
		
		return categories;
	}
}
