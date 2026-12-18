module ui.window;

import core.time : Duration, days, hours;
import std.algorithm : all, canFind, count;
import std.array : split;
import std.conv : to;
import std.datetime.systime : SysTime;
import std.range : empty, iota;
import std.stdio : stderr;
import std.string : toLower;

import adw.application : Application;
import adw.application_window : ApplicationWindow;
import adw.header_bar : HeaderBar;
import adw.navigation_page : NavigationPage;
import adw.navigation_view : NavigationView;
import adw.overlay_split_view : OverlaySplitView;
import adw.status_page : StatusPage;
import adw.toast : Toast;
import adw.toast_overlay : ToastOverlay;
import adw.toolbar_view : ToolbarView;
import gdk.display : Display;
import gio.simple_action : SimpleAction;
import glib.global : markupEscapeText;
import gobject.object : ObjectWrap;
import gtk.box : Box;
import gtk.button : Button;
import gtk.css_provider : CssProvider;
import gtk.custom_filter : CustomFilter;
import gtk.filter_list_model : FilterListModel;
import gtk.grid_view : GridView;
import gtk.image : Image;
import gtk.label : Label;
import gtk.list_box : ListBox;
import gtk.list_box_row : ListBoxRow;
import gtk.list_item : ListItem;
import gtk.no_selection : NoSelection;
import gtk.scrolled_window : ScrolledWindow;
import gtk.search_entry : SearchEntry;
import gtk.signal_list_item_factory : SignalListItemFactory;
import gtk.spinner : Spinner;
import gtk.stack : Stack;
import gtk.string_list : StringList;
import gtk.string_object : StringObject;
import gtk.style_context : StyleContext;
import gtk.types : Align, FilterChange, ListScrollFlags, Orientation, PolicyType, STYLE_PROVIDER_PRIORITY_APPLICATION;

import catalog.app : Catalog, CatalogApp;
import catalog.categories : Categories, Category;
import catalog.news : NewApp, News;
import host : Host;
import lang : Lang;
import net.address : openWebPage;
import net.http : Http;
import project : Project;
import settings : CatalogCheck, Settings, StartShelf, Style, WindowSize;
import sources : Sources;
import ui.card : AppCard;
import ui.page : AppPage;
import ui.preferences : StorePreferences;

private struct Shelf
{
	/// The same in every language, since the store saves it as the last viewed shelf
	string name;
	string label;
	string icon;
	StringList source;
	const(Category)* category;
	Label count;
}

final class StoreWindow : ApplicationWindow
{
	private enum size_t newShelf = 0;
	private enum size_t allShelf = 1;
	
	private CatalogApp[] apps;
	private size_t[string] appIndex;
	private Shelf[] shelves;
	private Shelf* shownShelf;
	private SysTime[string] addedAt;
	private bool isNewsLoading;
	private bool hidesIncompatible;
	private bool hidesWithoutDownload;
	private bool[] isOffered;
	private string newsError;
	/// A late answer to an older news load must change nothing
	private uint latestNews;
	private string[] searchWords;
	private uint latestParse;
	private bool hasFeed;
	
	private void delegate() reopen;
	private ToastOverlay toasts;
	private NavigationView navigation;
	private Stack content;
	private StatusPage failure;
	private StatusPage noResults;
	private Button searchAll;
	private ListBox sidebar;
	private SearchEntry search;
	private StringList appIds;
	private StringList newIds;
	private CustomFilter filter;
	private FilterListModel shownApps;
	private GridView grid;
	
	this(Application application, void delegate() reopen)
	{
		super(application);
		this.reopen = reopen;
		setTitle(Project.appName);
		applyStyle();
		restoreSize();
		connectCloseRequest(() { saveSize(); return false; });
		addShortcut("settings", "<Control>comma", () { new StorePreferences(&onSettingsChanged, reopen).present(this); });
		addShortcut("find", "<Control>f", () { search.grabFocus(); });
		
		appIds = new StringList;
		newIds = new StringList;
		toasts = new ToastOverlay;
		navigation = new NavigationView;
		navigation.add(new NavigationPage(makeSplitView(), Project.appName));
		// Selecting fills the grid, which must exist first
		applySettings();
		sidebar.selectRow(sidebar.getRowAtIndex(cast(int) startShelf()));
		navigation.connectPopped(() { search.grabFocus(); });
		toasts.setChild(navigation);
		setContent(toasts);
		
		loadCatalog();
	}
	
	void showMessage(string message, string linkUrl)
	{
		auto toast = new Toast(message);
		
		toast.setUseMarkup(false);
		if (linkUrl !is null)
		{
			toast.setButtonLabel(Lang.text("window.message.open_download_page"));
			toast.connectButtonClicked(() { openWebPage(linkUrl, (string error) { showMessage(error, null); }); });
		}
		toasts.addToast(toast);
	}
	
	private static void applyStyle()
	{
		auto provider = new CssProvider;
		
		provider.loadFromString(import("style.css"));
		StyleContext.addProviderForDisplay(Display.getDefault(), provider, STYLE_PROVIDER_PRIORITY_APPLICATION);
	}
	
	private OverlaySplitView makeSplitView()
	{
		auto split = new OverlaySplitView;
		
		split.setSidebarWidthFraction(0.2);
		split.setMaxSidebarWidth(240);
		split.setSidebar(makeSidebar());
		split.setContent(makeMain());
		
		return split;
	}
	
	private ToolbarView makeSidebar()
	{
		auto view = new ToolbarView;
		auto header = new HeaderBar;
		auto scroller = new ScrolledWindow;
		
		header.setShowEndTitleButtons(false);
		header.setTitleWidget(new Label(Project.appName));
		view.addTopBar(header);
		
		sidebar = new ListBox;
		sidebar.addCssClass("navigation-sidebar");
		shelves ~= Shelf("New", Lang.text("shelf.new"), "starred-symbolic", newIds);
		shelves ~= Shelf("All Apps", Lang.text("shelf.all"), "view-grid-symbolic", appIds);
		foreach (ref category; Categories.all())
		{
			shelves ~= Shelf(category.name, category.label, category.icon, appIds, &category);
		}
		foreach (ref shelf; shelves)
		{
			sidebar.append(makeShelfRow(shelf));
		}
		sidebar.connectRowSelected(&onShelfSelected);
		
		scroller.setPolicy(PolicyType.Never, PolicyType.Automatic);
		scroller.setChild(sidebar);
		view.setContent(scroller);
		
		return view;
	}
	
	private Box makeShelfRow(ref Shelf shelf)
	{
		auto row = new Box(Orientation.Horizontal, 12);
		auto name = new Label(shelf.label);
		auto count = new Label(null);
		
		row.append(Image.newFromIconName(shelf.icon));
		name.setXalign(0);
		name.setHexpand(true);
		row.append(name);
		count.addCssClass("dim-label");
		count.addCssClass("numeric");
		row.append(count);
		shelf.count = count;
		
		return row;
	}
	
	private ToolbarView makeMain()
	{
		auto view = new ToolbarView;
		auto header = new HeaderBar;
		
		search = new SearchEntry;
		search.setPlaceholderText(Lang.text("window.search.all"));
		search.setSizeRequest(420, -1);
		search.setKeyCaptureWidget(this);
		search.connectSearchChanged(&onSearchChanged);
		search.connectStopSearch(() { search.setText(""); });
		header.setTitleWidget(search);
		header.packEnd(makeSettingsButton());
		view.addTopBar(header);
		
		content = new Stack;
		content.addNamed(makeLoading(), "loading");
		failure = new StatusPage;
		failure.setIconName("network-offline-symbolic");
		failure.setTitle(Lang.text("catalog.failed"));
		failure.setChild(makeRetryButton());
		content.addNamed(failure, "failed");
		content.addNamed(makeNoResults(), "empty");
		content.addNamed(makeGrid(), "apps");
		content.setVisibleChildName("loading");
		view.setContent(content);
		
		return view;
	}
	
	private void addShortcut(string name, string accelerator, void delegate() onActivate)
	{
		auto action = new SimpleAction(name, null);
		
		action.connectActivate(onActivate);
		addAction(action);
		getApplication().setAccelsForAction("win." ~ name, [accelerator]);
	}
	
	private Button makeSettingsButton()
	{
		auto button = new Button;
		
		button.setIconName("emblem-system-symbolic");
		button.setTooltipText(Lang.text("window.settings.tooltip"));
		button.setActionName("win.settings");
		
		return button;
	}
	
	private Spinner makeLoading()
	{
		enum int size = 32;
		auto spinner = new Spinner;
		
		spinner.setSpinning(true);
		spinner.setSizeRequest(size, size);
		spinner.setHalign(Align.Center);
		spinner.setValign(Align.Center);
		
		return spinner;
	}
	
	private Button makeRetryButton()
	{
		auto retry = new Button;
		
		retry.setLabel(Lang.text("catalog.retry"));
		retry.setHalign(Align.Center);
		retry.addCssClass("pill");
		retry.addCssClass("suggested-action");
		retry.connectClicked(() {
			content.setVisibleChildName("loading");
			loadCatalog();
		});
		
		return retry;
	}
	
	private StatusPage makeNoResults()
	{
		noResults = new StatusPage;
		noResults.setIconName("edit-find-symbolic");
		noResults.addCssClass("compact");
		searchAll = new Button;
		searchAll.setHalign(Align.Center);
		searchAll.addCssClass("suggested-action");
		searchAll.connectClicked(() { sidebar.selectRow(sidebar.getRowAtIndex(allShelf)); });
		noResults.setChild(searchAll);
		
		return noResults;
	}
	
	/// A search only looks inside the chosen shelf
	private void describeNoResults()
	{
		noResults.setDescription(null);
		if (shownShelf is &shelves[newShelf] && newIds.getNItems() == 0)
		{
			noResults.setTitle(Lang.text(isNewsLoading ? "results.news_loading" : "results.news_failed"));
			noResults.setDescription(isNewsLoading ? null : markupEscapeText(newsError));
			searchAll.setVisible(false);
			
			return;
		}
		if (shownShelf is &shelves[allShelf])
		{
			noResults.setTitle(Lang.text("results.none"));
			searchAll.setVisible(false);
			
			return;
		}
		
		size_t elsewhere = iota(apps.length).count!(i => isOffered[i] && matchesSearch(apps[i]));
		
		noResults.setTitle(Lang.text("results.none_in", shownShelf.label));
		searchAll.setLabel(Lang.text(elsewhere == 1 ? "results.show_all.one" : "results.show_all.other", elsewhere));
		searchAll.setVisible(elsewhere > 0);
	}
	
	private ScrolledWindow makeGrid()
	{
		auto factory = new SignalListItemFactory;
		
		filter = new CustomFilter(&isShown);
		shownApps = new FilterListModel(appIds, filter);
		shownApps.connectItemsChanged(() { updateContent(); });
		
		factory.connectSetup((ObjectWrap item) { (cast(ListItem) item).setChild(new AppCard); });
		factory.connectBind((ObjectWrap item) {
			auto listItem = cast(ListItem) item;
			auto id = (cast(StringObject) listItem.getItem()).getString();
			
			(cast(AppCard) listItem.getChild()).show(apps[appIndex[id]]);
		});
		
		grid = new GridView(new NoSelection(shownApps), factory);
		grid.setMaxColumns(6);
		grid.setSingleClickActivate(true);
		grid.setCursorFromName("pointer");
		grid.addCssClass("app-grid");
		grid.connectActivate((uint position) {
			auto id = (cast(StringObject) shownApps.getItem(position)).getString();
			
			navigation.push(new AppPage(apps[appIndex[id]], addedAt.get(id, SysTime.init), &showMessage));
		});
		
		auto scroller = new ScrolledWindow;
		
		scroller.setPolicy(PolicyType.Never, PolicyType.Automatic);
		scroller.setChild(grid);
		
		return scroller;
	}
	
	private void loadCatalog()
	{
		Http.fetch(Catalog.feedUrl, catalogFreshFor(), (ubyte[] feed) {
			hasFeed = true;
			parseCatalog(feed);
		}, (string error) {
			// A cached feed may still be parsing, and it shows once it is done
			if (hasFeed)
			{
				showMessage(Lang.text("catalog.update_failed", error), null);
				
				return;
			}
			failure.setDescription(markupEscapeText(error));
			content.setVisibleChildName("failed");
		});
	}
	
	private void parseCatalog(ubyte[] feed)
	{
		uint parse = ++latestParse;
		
		Catalog.parseAsync(feed.idup, (CatalogApp[] parsed) {
			// The cached feed and the fresh one parse at the same time, and only the newest may show
			if (parse == latestParse)
			{
				showCatalog(parsed);
			}
		}, (string error) {
			if (parse != latestParse)
			{
				return;
			}
			if (apps.length)
			{
				showMessage(Lang.text("catalog.unknown_format", error), null);
				
				return;
			}
			failure.setDescription(markupEscapeText(Lang.text("catalog.unknown_format", error)));
			content.setVisibleChildName("failed");
		});
	}
	
	private void showCatalog(CatalogApp[] parsed)
	{
		// New may name apps the new catalog lacks. It empties first and refills from its cache.
		newIds.splice(0, newIds.getNItems(), null);
		addedAt = null;
		apps = parsed;
		appIndex = null;
		
		string[] ids;
		
		foreach (i, app; apps)
		{
			appIndex[app.id] = i;
			ids ~= app.id;
		}
		updateOffered();
		appIds.splice(0, appIds.getNItems(), ids);
		loadNews();
		updateCounts();
		updateContent();
	}
	
	private void loadNews()
	{
		uint thisLoad = ++latestNews;
		
		isNewsLoading = true;
		News.load((NewApp[] news) {
			string[] ids;
			
			if (thisLoad != latestNews)
			{
				return;
			}
			isNewsLoading = false;
			addedAt = null;
			foreach (app; news)
			{
				// The catalog repository adds an app before its feed does, and the newest may not be in the feed yet
				if (app.id in appIndex)
				{
					ids ~= app.id;
					addedAt[app.id] = app.addedAt;
				}
			}
			newIds.splice(0, newIds.getNItems(), ids);
			updateCounts();
			updateContent();
		}, (string error) {
			if (thisLoad != latestNews)
			{
				return;
			}
			isNewsLoading = false;
			newsError = error;
			// An empty New is no place to start. The store opens on every app instead, and New keeps the reason.
			if (newIds.getNItems() == 0 && shownShelf is &shelves[newShelf])
			{
				sidebar.selectRow(sidebar.getRowAtIndex(allShelf));
			}
			updateContent();
		});
	}
	
	private void updateCounts()
	{
		auto counts = new size_t[shelves.length];
		
		foreach (i, ref app; apps)
		{
			if (!isOffered[i] || !matchesSearch(app))
			{
				continue;
			}
			foreach (shelfIndex, ref shelf; shelves)
			{
				bool isOnShelf = shelf.source is newIds ? (app.id in addedAt) !is null
					: shelf.category is null || shelf.category.contains(app);
				if (isOnShelf)
				{
					counts[shelfIndex]++;
				}
			}
		}
		foreach (shelfIndex, ref shelf; shelves)
		{
			shelf.count.setText(counts[shelfIndex].to!string);
		}
	}
	
	private void onSettingsChanged()
	{
		applySettings();
		updateOffered();
		updateCounts();
		refilter();
	}
	
	private void applySettings()
	{
		import adw.style_manager : StyleManager;
		import adw.types : ColorScheme;
		
		static immutable ColorScheme[Style.max + 1] schemes = [ColorScheme.Default, ColorScheme.ForceLight, ColorScheme.ForceDark];
		
		StyleManager.getDefault().setColorScheme(schemes[Settings.value("Appearance", "style", Style.system)]);
		hidesIncompatible = Settings.value("Browse", "hideIncompatible", Settings.hidesIncompatibleByDefault);
		hidesWithoutDownload = Settings.value("Browse", "hideWithoutDownload", Settings.hidesWithoutDownloadByDefault);
	}
	
	private void updateOffered()
	{
		isOffered.length = apps.length;
		foreach (i, ref app; apps)
		{
			isOffered[i] = (!hidesIncompatible || Host.canRun(app)) && (!hidesWithoutDownload || Sources.canFind(app));
		}
	}
	
	private size_t startShelf()
	{
		final switch (Settings.value("Browse", "startOn", StartShelf.newApps))
		{
			case StartShelf.newApps:
				return newShelf;
			case StartShelf.allApps:
				return allShelf;
			case StartShelf.last:
				string name = Settings.value!string("Browse", "lastShelf", null);
				
				foreach (i, ref shelf; shelves)
				{
					if (shelf.name == name)
					{
						return i;
					}
				}
				
				return newShelf;
		}
	}
	
	private Duration catalogFreshFor()
	{
		final switch (Settings.value("Catalog", "checkEvery", CatalogCheck.everyStart))
		{
			case CatalogCheck.everyStart:
				return Duration.zero;
			case CatalogCheck.hourly:
				return 1.hours;
			case CatalogCheck.daily:
				return 1.days;
		}
	}
	
	private void updateContent()
	{
		if (!apps.length)
		{
			return;
		}
		describeNoResults();
		content.setVisibleChildName(shownApps.getNItems() ? "apps" : "empty");
	}
	
	private bool isShown(ObjectWrap item)
	{
		size_t index = appIndex[(cast(StringObject) item).getString()];
		const app = &apps[index];
		
		if (!isOffered[index])
		{
			return false;
		}
		if (shownShelf.category !is null && !shownShelf.category.contains(*app))
		{
			return false;
		}
		
		return matchesSearch(*app);
	}
	
	private bool matchesSearch(const ref CatalogApp app)
	{
		return searchWords.all!(word => app.searchText.canFind(word));
	}
	
	private void onShelfSelected(ListBoxRow row)
	{
		if (row is null)
		{
			return;
		}
		shownShelf = &shelves[row.getIndex()];
		try
		{
			Settings.setValue("Browse", "lastShelf", shownShelf.name);
		}
		catch (Exception error)
		{
			stderr.writeln("The last list was not saved: ", error.msg);
		}
		search.setPlaceholderText(shownShelf is &shelves[allShelf] ? Lang.text("window.search.all") : Lang.text("window.search.shelf", shownShelf.label));
		shownApps.setModel(shownShelf.source);
		refilter();
		// Each list starts at its top. The grid keeps its place by the item it shows, and undoes a move of the scroll bar alone.
		if (shownApps.getNItems() > 0)
		{
			grid.scrollTo(0, ListScrollFlags.None, null);
		}
	}
	
	/// A new search starts on All Apps, so it finds the app wherever it is
	private void onSearchChanged()
	{
		bool isNewSearch = searchWords.empty;
		
		searchWords = search.getText().toLower.split;
		updateCounts();
		if (isNewSearch && !searchWords.empty && shownShelf !is &shelves[allShelf])
		{
			sidebar.selectRow(sidebar.getRowAtIndex(allShelf));
			
			return;
		}
		refilter();
	}
	
	/// A result count that stays at zero sends no change signal, and the empty page updates here
	private void refilter()
	{
		filter.changed(FilterChange.Different);
		updateContent();
	}
	
	private void restoreSize()
	{
		WindowSize size;
		
		try
		{
			size = Settings.windowSize();
		}
		catch (Exception error)
		{
			stderr.writeln("The window size was not read: ", error.msg);
		}
		setDefaultSize(size.width, size.height);
		if (size.isMaximized)
		{
			maximize();
		}
	}
	
	void saveSize()
	{
		WindowSize size;
		
		getDefaultSize(size.width, size.height);
		size.isMaximized = isMaximized();
		try
		{
			Settings.setWindowSize(size);
		}
		catch (Exception error)
		{
			stderr.writeln("The window size was not saved: ", error.msg);
		}
	}
}
