module ui.card;

import gtk.box : Box;
import gtk.label : Label;
import gtk.types : Align, Orientation;
import pango.types : EllipsizeMode;

import catalog.app : CatalogApp;
import ui.tile : AppIcon;

final class AppCard : Box
{
	private AppIcon icon;
	private Label name;
	private Label summary;
	
	this()
	{
		super(Orientation.Horizontal, 14);
		addCssClass("app-card");
		
		icon = new AppIcon(56);
		append(icon);
		
		auto text = new Box(Orientation.Vertical, 3);
		
		text.setValign(Align.Center);
		text.setHexpand(true);
		append(text);
		
		name = new Label(null);
		name.setXalign(0);
		name.setEllipsize(EllipsizeMode.End);
		name.addCssClass("app-card-name");
		text.append(name);
		
		summary = new Label(null);
		summary.setXalign(0);
		summary.setWrap(true);
		summary.setLines(2);
		summary.setYalign(0);
		summary.setEllipsize(EllipsizeMode.End);
		summary.addCssClass("app-card-summary");
		text.append(summary);
	}
	
	void show(const ref CatalogApp app)
	{
		name.setText(app.name);
		summary.setText(app.summary);
		icon.show(app);
	}
}
