module ui.page;

import std.algorithm : canFind, filter, map, sort, uniq;
import std.array : array, join, split;
import std.conv : to;
import std.datetime.systime : SysTime;
import std.format : format;

import adw.carousel : Carousel;
import adw.carousel_indicator_dots : CarouselIndicatorDots;
import adw.clamp : Clamp;
import adw.header_bar : HeaderBar;
import adw.navigation_page : NavigationPage;
import adw.toolbar_view : ToolbarView;
import gdk.display : Display;
import gio.global : contentTypeGetDescription;
import gtk.adjustment : Adjustment;
import gtk.box : Box;
import gtk.button : Button;
import gtk.css_provider : CssProvider;
import gtk.label : Label;
import gtk.overlay : Overlay;
import gtk.picture : Picture;
import gtk.scrolled_window : ScrolledWindow;
import gtk.style_context : StyleContext;
import gtk.types : Align, ContentFit, Orientation, PolicyType, STYLE_PROVIDER_PRIORITY_APPLICATION;
import gtk.widget : Widget;
import pango.types : EllipsizeMode, WrapMode;

import catalog.app : CatalogApp;
import catalog.categories : Categories;
import catalog.details : AppDetails, Details, Release;
import host : Host;
import installs : InstallJob, MessageHandler;
import lang : Lang;
import net.address : WebAddress, openWebPage;
import net.images : Accent, Images, LoadedImage;
import sources : Sources;
import ui.install : InstallControl;
import ui.tile : AppIcon;

final class AppPage : NavigationPage
{
	private enum int contentWidth = 1040;
	/// Characters on one line of the description, which stays easy to read
	private enum int readableWidth = 75;
	/// About the characters that fit in the summary's two lines in the top band
	private enum size_t summaryChars = 150;
	private enum int gap = 32;
	
	private static uint pageCount;
	
	private CatalogApp app;
	private SysTime addedAt;
	private MessageHandler showMessage;
	private Label nameLabel;
	private Label authorsLabel;
	private HeaderBar header;
	private Box facts;
	private Box links;
	private Box whatsNew;
	private Box about;
	private Box hero;
	private string heroClass;
	private CssProvider heroStyle;
	/// Set once the page leaves, since pictures that arrive later must change nothing
	private bool isGone;
	
	this(CatalogApp app, SysTime addedAt, MessageHandler showMessage)
	{
		this.app = app;
		this.addedAt = addedAt;
		this.showMessage = showMessage;
		
		auto view = new ToolbarView;
		
		// The content asks for the scale factor, which needs the page to exist first
		super(view, app.name);
		header = new HeaderBar;
		header.setShowTitle(false);
		view.addTopBar(header);
		view.setExtendContentToTopEdge(true);
		view.setContent(makeContent());
		connectHidden(() {
			isGone = true;
			removeHeroStyle();
		});
		Details.load(app.id, &showDetails);
	}
	
	private void showDetails(AppDetails details)
	{
		if (isGone)
		{
			return;
		}
		if (details.name.length)
		{
			setTitle(details.name);
			nameLabel.setLabel(details.name);
		}
		if (Sources.canFind(app))
		{
			InstallJob.of(app).addName(details.name);
			InstallJob.of(app).addName(details.desktopName);
		}
		if (details.developer.length)
		{
			authorsLabel.setLabel(details.developer);
			authorsLabel.setVisible(true);
		}
		if (details.version_.length)
		{
			facts.append(makeFact(Lang.text("page.fact.version"), details.version_));
		}
		if (details.isTerminal)
		{
			facts.append(makeFact(Lang.text("page.fact.runs_in"), Lang.text("page.fact.runs_in.terminal")));
		}
		addLink(Lang.text("page.link.homepage"), details.homepage);
		addLink(Lang.text("page.link.help"), details.help);
		addLink(Lang.text("page.link.bug"), details.bugTracker);
		addLink(Lang.text("page.link.donate"), details.donation);
		showRelease(details.latestRelease);
		if (details.description.length > app.description.length)
		{
			fillAbout(details.description);
		}
		showFileTypes(details.mimeTypes);
	}
	
	private void addLink(string label, string url)
	{
		// The facts strip already links the website of an app with a download
		bool isWebsite = Sources.canFind(app) && WebAddress.parse(url).host == WebAddress.parse(app.websiteUrl()).host;
		
		if (!WebAddress.parse(url).isWeb || isWebsite)
		{
			return;
		}
		
		auto button = new Button;
		
		button.setLabel(label);
		button.setCursorFromName("pointer");
		button.connectClicked(() { openUrl(url); });
		links.append(button);
		links.setVisible(true);
	}
	
	private void showRelease(Release release)
	{
		// A release without notes tells nothing the Version fact does not
		if (release.date == SysTime.init || !release.notes.length)
		{
			return;
		}
		auto title = new Label(release.version_.length
			? Lang.text("page.release", release.version_, dateOf(release.date))
			: dateOf(release.date));
		title.setXalign(0);
		title.addCssClass("dim-label");
		whatsNew.append(title);
		foreach (paragraph; paragraphsOf(release.notes))
		{
			whatsNew.append(makeParagraph(paragraph));
		}
		whatsNew.setVisible(true);
	}
	
	private static string dateOf(SysTime time)
	{
		return Lang.text("date.format", time.day, Lang.text("month." ~ (cast(int) time.month).to!string), time.year);
	}
	
	private void showFileTypes(string[] mimeTypes)
	{
		if (!mimeTypes.length)
		{
			return;
		}
		// The system names only the types it knows, and gives the bare type for the rest
		string[] names = mimeTypes.map!(type => contentTypeGetDescription(type))
			.filter!(name => !name.canFind('/')).array.sort.uniq.array;
		if (!names.length)
		{
			return;
		}
		
		auto label = new Label(Lang.text("page.opens", names.join(", ")));
		
		label.setXalign(0);
		label.setWrap(true);
		label.setMaxWidthChars(readableWidth);
		label.addCssClass("dim-label");
		about.append(label);
	}
	
	private ScrolledWindow makeContent()
	{
		auto scroller = new ScrolledWindow;
		auto column = new Box(Orientation.Vertical, 0);
		auto body = new Box(Orientation.Vertical, 0);
		
		scroller.setPolicy(PolicyType.Never, PolicyType.Automatic);
		column.append(makeHero());
		body.addCssClass("page-body");
		body.append(clamp(makeBody()));
		column.append(body);
		scroller.setChild(column);
		// The page keeps showing whose it is after the top band scrolls out of view
		scroller.getVadjustment().connectValueChanged((Adjustment adjustment) {
			header.setShowTitle(adjustment.getValue() > hero.getHeight());
		});
		
		return scroller;
	}
	
	private static Clamp clamp(Widget child)
	{
		auto clamp = new Clamp;
		
		clamp.setMaximumSize(contentWidth);
		clamp.setTighteningThreshold(contentWidth);
		clamp.setChild(child);
		
		return clamp;
	}
	
	private Box makeHero()
	{
		auto row = new Box(Orientation.Horizontal, gap);
		auto text = new Box(Orientation.Vertical, 6);
		
		hero = new Box(Orientation.Vertical, 0);
		hero.addCssClass("hero");
		heroClass = "hero-" ~ (++pageCount).to!string;
		hero.addCssClass(heroClass);
		
		row.append(makeIcon());
		text.setValign(Align.Center);
		text.setHexpand(true);
		nameLabel = new Label(app.name);
		nameLabel.setXalign(0);
		nameLabel.setWrap(true);
		nameLabel.addCssClass("hero-name");
		text.append(nameLabel);
		if (app.summary.length && app.summary != app.name)
		{
			auto summary = new Label(app.summary);
			
			summary.setXalign(0);
			summary.setWrap(true);
			// Some apps give their whole description as the summary
			summary.setLines(2);
			summary.setEllipsize(EllipsizeMode.End);
			summary.addCssClass("hero-summary");
			text.append(summary);
		}
		authorsLabel = new Label(app.authorNames);
		authorsLabel.setXalign(0);
		authorsLabel.setWrap(true);
		authorsLabel.addCssClass("hero-authors");
		authorsLabel.setVisible(app.authors.length > 0);
		text.append(authorsLabel);
		
		auto actions = new Box(Orientation.Vertical, 8);
		
		actions.addCssClass("hero-actions");
		actions.append(Sources.canFind(app) ? new InstallControl(app, showMessage) : makeNoDownload());
		text.append(actions);
		row.append(text);
		
		hero.append(clamp(row));
		
		return hero;
	}
	
	private AppIcon makeIcon()
	{
		auto icon = new AppIcon(128);
		
		icon.show(app, &tintHero);
		
		return icon;
	}
	
	private Box makeNoDownload()
	{
		auto row = new Box(Orientation.Horizontal, 12);
		auto button = new Button;
		auto note = new Label(Lang.text("page.no_download"));
		
		button.setLabel(Lang.text("page.open_website"));
		button.addCssClass("suggested-action");
		button.setSizeRequest(InstallControl.mainWidth, -1);
		button.connectClicked(() { openUrl(app.websiteUrl()); });
		row.append(button);
		note.addCssClass("dim-label");
		row.append(note);
		
		return row;
	}
	
	private void tintHero(Accent accent)
	{
		if (isGone)
		{
			return;
		}
		removeHeroStyle();
		heroStyle = new CssProvider;
		heroStyle.loadFromString(format(
			".%1$s { background: linear-gradient(to bottom, rgba(%2$s, 0.42), rgba(%2$s, 0.14) 70%%, rgba(%2$s, 0)); }",
			heroClass, format("%d, %d, %d", channel(accent.red), channel(accent.green), channel(accent.blue))));
		StyleContext.addProviderForDisplay(Display.getDefault(), heroStyle, STYLE_PROVIDER_PRIORITY_APPLICATION);
	}
	
	private void removeHeroStyle()
	{
		if (heroStyle !is null)
		{
			StyleContext.removeProviderForDisplay(Display.getDefault(), heroStyle);
			heroStyle = null;
		}
	}
	
	private static int channel(float value)
	{
		return cast(int)(value * 255 + 0.5);
	}
	
	private Box makeBody()
	{
		auto body = new Box(Orientation.Vertical, gap);
		
		body.append(makeFacts());
		links = new Box(Orientation.Horizontal, 8);
		links.setVisible(false);
		body.append(links);
		if (app.screenshotUrls.length)
		{
			body.append(makeScreenshots());
		}
		whatsNew = makeSection(Lang.text("page.whats_new"));
		whatsNew.setVisible(false);
		body.append(whatsNew);
		about = makeSection(Lang.text("page.about"));
		fillAbout(app.description.length ? app.description : Lang.text("page.about.none"));
		// A short description the top band shows whole as the summary needs no section of its own
		about.setVisible(app.description != app.summary || app.summary.length > summaryChars);
		body.append(about);
		
		return body;
	}
	
	private static Box makeSection(string title)
	{
		auto section = new Box(Orientation.Vertical, 12);
		auto heading = new Label(title);
		
		heading.setXalign(0);
		heading.addCssClass("section-heading");
		section.append(heading);
		
		return section;
	}
	
	private void fillAbout(string text)
	{
		about.setVisible(true);
		while (about.getLastChild() !is about.getFirstChild())
		{
			about.remove(about.getLastChild());
		}
		foreach (paragraph; paragraphsOf(text))
		{
			about.append(makeParagraph(paragraph));
		}
	}
	
	private static string[] paragraphsOf(string text)
	{
		import std.algorithm : startsWith;
		
		string[] paragraphs;
		
		foreach (line; text.split("\n"))
		{
			bool continuesList = line.startsWith("- ") && paragraphs.length && paragraphs[$ - 1].startsWith("- ");
			
			if (continuesList)
			{
				paragraphs[$ - 1] ~= "\n" ~ line;
			}
			else
			{
				paragraphs ~= line;
			}
		}
		
		return paragraphs;
	}
	
	private static Label makeParagraph(string text)
	{
		auto label = new Label(text);
		
		label.setXalign(0);
		label.setWrap(true);
		label.setWrapMode(WrapMode.WordChar);
		label.setSelectable(true);
		label.setMaxWidthChars(readableWidth);
		// Without this the label fills the column, and the width limit has no effect
		label.setHalign(Align.Start);
		label.addCssClass("description");
		
		return label;
	}
	
	private Box makeFacts()
	{
		auto categories = Categories.labelsOf(app);
		
		facts = new Box(Orientation.Horizontal, 0);
		facts.setHomogeneous(true);
		facts.addCssClass("facts");
		if (categories.length)
		{
			facts.append(makeFact(Lang.text("page.fact.category"), categories.join(", ")));
		}
		facts.append(makeFact(Lang.text("page.fact.license"), app.license.length ? readableLicense(app.license) : Lang.text("page.fact.license.none")));
		if (app.glibcRequired.length)
		{
			facts.append(makeCompatibility());
		}
		if (addedAt != SysTime.init)
		{
			facts.append(makeFact(Lang.text("page.fact.added"), dateOf(addedAt)));
		}
		// Without a download, the page's main button already opens the website
		if (Sources.canFind(app))
		{
			auto fact = makeFact(Lang.text("page.fact.website"), null);
			auto link = new Button;
			
			link.setLabel(WebAddress.parse(app.websiteUrl()).host);
			link.setHalign(Align.Start);
			link.addCssClass("link");
			link.addCssClass("fact-link");
			link.setCursorFromName("pointer");
			link.connectClicked(() { openUrl(app.websiteUrl()); });
			fact.append(link);
			facts.append(fact);
		}
		
		return facts;
	}
	
	/// SPDX marks a license it has no name for as LicenseRef-name, and some entries repeat it, such as
	/// "LicenseRef-proprietaryLicenseRef-proprietary". People only need the name.
	private static string readableLicense(string license)
	{
		string[] names;
		
		foreach (name; license.split("LicenseRef-"))
		{
			if (name.length && !names.canFind(name))
			{
				names ~= name;
			}
		}
		
		return names.join(" ");
	}
	
	private Box makeFact(string title, string value)
	{
		auto fact = new Box(Orientation.Vertical, 2);
		auto titleLabel = new Label(title);
		
		fact.addCssClass("fact");
		titleLabel.setXalign(0);
		titleLabel.addCssClass("fact-title");
		fact.append(titleLabel);
		if (value !is null)
		{
			auto valueLabel = new Label(value);
			
			valueLabel.setXalign(0);
			valueLabel.setWrap(true);
			valueLabel.setSelectable(true);
			fact.append(valueLabel);
		}
		
		return fact;
	}
	
	private Box makeCompatibility()
	{
		string host = Host.glibc();
		auto fact = makeFact(Lang.text("page.fact.needs"), Lang.text("page.fact.needs.glibc", app.glibcRequired));
		
		if (!Host.canRun(app))
		{
			auto warning = new Label(Lang.text("page.fact.needs.warning", host));
			
			warning.setXalign(0);
			warning.setWrap(true);
			warning.addCssClass("warning");
			fact.append(warning);
		}
		
		return fact;
	}
	
	/// Has step buttons, since a mouse cannot swipe
	private Box makeScreenshots()
	{
		auto box = new Box(Orientation.Vertical, 10);
		auto overlay = new Overlay;
		auto carousel = new Carousel;
		auto dots = new CarouselIndicatorDots;
		auto previous = makeStepButton("go-previous-symbolic", Lang.text("page.screenshot.previous"), Align.Start);
		auto next = makeStepButton("go-next-symbolic", Lang.text("page.screenshot.next"), Align.End);
		
		// Screenshots join as they arrive, and one that fails to load leaves no empty space
		box.setVisible(false);
		carousel.setSizeRequest(-1, 440);
		carousel.setSpacing(gap);
		overlay.addCssClass("screenshot-stage");
		overlay.setChild(carousel);
		overlay.addOverlay(previous);
		overlay.addOverlay(next);
		box.append(overlay);
		dots.setCarousel(carousel);
		box.append(dots);
		
		void updateSteps()
		{
			uint pages = carousel.getNPages();
			double position = carousel.getPosition();
			
			previous.setVisible(pages > 1 && position > 0.5);
			next.setVisible(pages > 1 && position < pages - 1.5);
			dots.setVisible(pages > 1);
		}
		
		previous.connectClicked(() { stepTo(carousel, cast(int)(carousel.getPosition() + 0.5) - 1); });
		next.connectClicked(() { stepTo(carousel, cast(int)(carousel.getPosition() + 0.5) + 1); });
		carousel.connectPageChanged(() { updateSteps(); });
		foreach (url; app.screenshotUrls)
		{
			Images.load(url, 1400, (LoadedImage image) {
				if (isGone)
				{
					return;
				}
				carousel.append(makeScreenshot(image));
				updateSteps();
				box.setVisible(true);
			});
		}
		
		return box;
	}
	
	private static Button makeStepButton(string icon, string tooltip, Align side)
	{
		auto button = new Button;
		
		button.setIconName(icon);
		button.setTooltipText(tooltip);
		button.addCssClass("osd");
		button.addCssClass("circular");
		button.setHalign(side);
		button.setValign(Align.Center);
		button.setMarginStart(12);
		button.setMarginEnd(12);
		button.setVisible(false);
		
		return button;
	}
	
	private static void stepTo(Carousel carousel, int page)
	{
		if (page >= 0 && page < carousel.getNPages())
		{
			carousel.scrollTo(carousel.getNthPage(page), true);
		}
	}
	
	private static Picture makeScreenshot(LoadedImage image)
	{
		auto view = Picture.newForPaintable(image.texture);
		
		view.setContentFit(ContentFit.ScaleDown);
		view.setHexpand(true);
		view.addCssClass("screenshot");
		
		return view;
	}
	
	private void openUrl(string url)
	{
		openWebPage(url, (string error) { showMessage(error, null); });
	}
}

unittest
{
	assert(AppPage.readableLicense("MIT") == "MIT");
	assert(AppPage.readableLicense("LicenseRef-proprietaryLicenseRef-proprietary") == "proprietary");
	assert(AppPage.readableLicense("LicenseRef-freeware") == "freeware");
}
