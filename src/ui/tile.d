module ui.tile;

import std.conv : to;
import std.uni : isAlphaNum, toUpper;
import std.utf : byDchar;

import gtk.image : Image;
import gtk.label : Label;
import gtk.stack : Stack;
import gtk.types : Align, StackTransitionType;

import catalog.app : CatalogApp;
import net.images : Accent, Images, LoadedImage;

alias AccentHandler = void delegate(Accent accent);

final class LetterTile : Label
{
	/// The number of tile-N colours in style.css
	private enum uint colourCount = 8;
	
	private string colourClass;
	
	this(int size)
	{
		super(null);
		addCssClass("letter-tile");
		setSizeRequest(size, size);
		setHalign(Align.Center);
		setValign(Align.Center);
		if (size >= 96)
		{
			addCssClass("letter-tile-large");
		}
	}
	
	void show(string name)
	{
		if (colourClass !is null)
		{
			removeCssClass(colourClass);
		}
		colourClass = "tile-" ~ (colourOf(name) % colourCount).to!string;
		addCssClass(colourClass);
		setText(initialOf(name));
	}
	
	private static string initialOf(string name)
	{
		foreach (character; name.byDchar)
		{
			if (isAlphaNum(character))
			{
				return [toUpper(character)].to!string;
			}
		}
		
		return "?";
	}
	
	private static uint colourOf(string name)
	{
		enum uint fnvOffsetBasis = 2166136261;
		enum uint fnvPrime = 16777619;
		uint hash = fnvOffsetBasis;
		
		foreach (character; name)
		{
			hash = (hash ^ character) * fnvPrime;
		}
		
		return hash;
	}
}

final class AppIcon : Stack
{
	private int size;
	private LetterTile tile;
	private Image icon;
	private string shownUrl;
	
	this(int size)
	{
		this.size = size;
		setValign(Align.Center);
		setTransitionType(StackTransitionType.Crossfade);
		setTransitionDuration(200);
		tile = new LetterTile(size);
		addNamed(tile, "tile");
		icon = new Image;
		icon.setPixelSize(size);
		addNamed(icon, "icon");
	}
	
	void show(const ref CatalogApp app, AccentHandler onAccent = null)
	{
		tile.show(app.name);
		setVisibleChildFull("tile", StackTransitionType.None);
		shownUrl = app.iconUrl;
		if (app.iconUrl is null)
		{
			return;
		}
		
		string url = app.iconUrl;
		
		Images.load(url, size * getScaleFactor(), (LoadedImage image) {
			// A grid card may show another app by the time the icon arrives
			if (shownUrl != url)
			{
				return;
			}
			icon.setFromPaintable(image.texture);
			setVisibleChildName("icon");
			if (onAccent !is null)
			{
				onAccent(image.accent);
			}
		});
	}
}
