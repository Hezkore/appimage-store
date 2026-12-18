module ui.install;

import std.format : format;

import adw.alert_dialog : AlertDialog;
import adw.types : ResponseAppearance;
import glib.global : markupEscapeText;
import gtk.box : Box;
import gtk.button : Button;
import gtk.label : Label;
import gtk.overlay : Overlay;
import gtk.progress_bar : ProgressBar;
import gtk.revealer : Revealer;
import gtk.spinner : Spinner;
import gtk.stack : Stack;
import gtk.types : Align, Orientation, RevealerTransitionType, StackTransitionType;

import catalog.app : CatalogApp;
import installs : InstallJob, InstallState, MessageHandler;
import lang : Lang;
import net.cache : Cache;

final class InstallControl : Box
{
	/// Pages without the control line up with it
	enum int mainWidth = 220;
	
	private InstallJob job;
	private Button main;
	private Stack mainContent;
	private ProgressBar progress;
	private Label progressLabel;
	private Revealer secondReveal;
	private Stack second;
	private Button update;
	private Label noteLabel;
	
	this(const ref CatalogApp app, MessageHandler showMessage)
	{
		super(Orientation.Horizontal, 0);
		setHalign(Align.Start);
		
		main = new Button;
		main.setSizeRequest(mainWidth, -1);
		main.addCssClass("install-button");
		main.setChild(makeMainContent());
		main.connectClicked(&onMainClicked);
		append(main);
		
		secondReveal = new Revealer;
		secondReveal.setTransitionType(RevealerTransitionType.SlideRight);
		secondReveal.setTransitionDuration(200);
		secondReveal.setChild(makeSecond());
		append(secondReveal);
		
		job = InstallJob.of(app);
		connectMap(() {
			job.attach(&show, showMessage);
			job.refresh();
			show();
		});
		connectUnmap(() { job.detach(&show); });
	}
	
	private Stack makeMainContent()
	{
		mainContent = new Stack;
		mainContent.setTransitionType(StackTransitionType.Crossfade);
		mainContent.setTransitionDuration(120);
		mainContent.addNamed(new Label(Lang.text("button.install")), "idle");
		mainContent.addNamed(makeBusy(Lang.text("install.finding")), "finding");
		mainContent.addNamed(makeProgress(), "downloading");
		mainContent.addNamed(new Label(Lang.text("button.open")), "downloaded");
		mainContent.addNamed(new Label(Lang.text("button.show_in_folder")), "saved");
		mainContent.addNamed(new Label(Lang.text("button.install")), "moved");
		mainContent.addNamed(new Label(Lang.text("button.launch")), "installed");
		mainContent.addNamed(makeBusy(Lang.text("install.removing")), "removing");
		
		return mainContent;
	}
	
	private Stack makeSecond()
	{
		auto installedButtons = new Box(Orientation.Horizontal, 0);
		auto remove = makeSecondButton(Lang.text("button.remove"), &onRemoveClicked);
		
		second = new Stack;
		second.setTransitionType(StackTransitionType.Crossfade);
		second.setTransitionDuration(120);
		second.setHhomogeneous(false);
		second.addNamed(makeSecondButton(Lang.text("button.cancel"), () { job.cancel(); }), "finding");
		second.addNamed(makeSecondButton(Lang.text("button.cancel"), () { job.cancel(); }), "downloading");
		second.addNamed(makeSecondButton(Lang.text("button.show_in_folder"), () { job.showInFolder(); }), "downloaded");
		update = makeSecondButton(Lang.text("button.update"), () { job.update(); });
		installedButtons.append(update);
		remove.addCssClass("destructive-action");
		installedButtons.append(remove);
		second.addNamed(installedButtons, "installed");
		noteLabel = new Label(null);
		noteLabel.addCssClass("dim-label");
		noteLabel.setWrap(true);
		noteLabel.setMaxWidthChars(40);
		noteLabel.setXalign(0);
		noteLabel.setMarginStart(12);
		second.addNamed(noteLabel, "note");
		
		return second;
	}
	
	private void show()
	{
		import std.conv : to;
		
		string name = job.state.to!string;
		string note = noteMarkup();
		
		mainContent.setVisibleChildName(name);
		if (job.isBusy)
		{
			main.removeCssClass("suggested-action");
			main.addCssClass("install-busy");
		}
		else
		{
			main.removeCssClass("install-busy");
			main.addCssClass("suggested-action");
		}
		if (job.state == InstallState.downloading)
		{
			showProgress();
		}
		if (job.state == InstallState.installed)
		{
			update.setVisible(job.installed.updateAction() !is null);
		}
		noteLabel.setMarkup(note);
		
		string secondName = second.getChildByName(name) !is null ? name : (note.length ? "note" : null);
		
		if (secondName !is null)
		{
			second.setVisibleChildName(secondName);
		}
		secondReveal.setRevealChild(secondName !is null);
	}
	
	private string noteMarkup()
	{
		switch (job.state)
		{
			case InstallState.saved:
				return format(`%s <a href="%s">%s</a>`, markupEscapeText(Lang.text("install.no_installer")),
					InstallJob.installerUrl, markupEscapeText(Lang.text("install.get_installer")));
			case InstallState.moved:
				return markupEscapeText(Lang.text("install.file_moved"));
			default:
				return markupEscapeText(job.note);
		}
	}
	
	private void onMainClicked()
	{
		final switch (job.state)
		{
			case InstallState.idle:
			case InstallState.moved:
				job.start();
				break;
			case InstallState.finding:
			case InstallState.downloading:
			case InstallState.removing:
				break;
			case InstallState.downloaded:
				job.open();
				break;
			case InstallState.saved:
				job.showInFolder();
				break;
			case InstallState.installed:
				job.launch();
				break;
		}
	}
	
	/// The store asks before it moves files itself
	private void onRemoveClicked()
	{
		if (job.removesItself())
		{
			job.remove();
			
			return;
		}
		auto dialog = new AlertDialog(Lang.text("install.trash.heading", job.installed.entry.getName()),
			Lang.text(job.trashesAppImage() ? "install.trash.body" : "install.trash.entry_body"));
		dialog.addResponse("cancel", Lang.text("button.cancel"));
		dialog.addResponse("trash", Lang.text("install.trash.confirm"));
		dialog.setResponseAppearance("trash", ResponseAppearance.Destructive);
		dialog.setDefaultResponse("cancel");
		dialog.setCloseResponse("cancel");
		dialog.connectResponse(null, (string response) {
			if (response == "trash")
			{
				job.trash();
			}
		});
		dialog.present(this);
	}
	
	private void showProgress()
	{
		if (job.total == 0)
		{
			progress.pulse();
			progressLabel.setText(job.received == 0 ? Lang.text("install.starting") : Lang.text("size.megabytes", megabytesOf(job.received, 1)));
			
			return;
		}
		progress.setFraction(cast(double) job.received / job.total);
		progressLabel.setText(Lang.text("install.progress", megabytesOf(job.received, 0), megabytesOf(job.total, 0)));
	}
	
	private static string megabytesOf(ulong bytes, int decimals)
	{
		return format("%.*f", decimals, bytes / cast(double) Cache.megabyte);
	}
	
	private Box makeBusy(string text)
	{
		auto content = new Box(Orientation.Horizontal, 8);
		auto spinner = new Spinner;
		
		content.setHalign(Align.Center);
		spinner.setSpinning(true);
		content.append(spinner);
		content.append(new Label(text));
		
		return content;
	}
	
	private Overlay makeProgress()
	{
		auto overlay = new Overlay;
		
		progress = new ProgressBar;
		progress.addCssClass("install-progress");
		progress.setValign(Align.Fill);
		overlay.setChild(progress);
		progressLabel = new Label(null);
		progressLabel.addCssClass("numeric");
		overlay.addOverlay(progressLabel);
		
		return overlay;
	}
	
	private Button makeSecondButton(string label, void delegate() onClick)
	{
		auto button = new Button;
		
		button.setLabel(label);
		button.setMarginStart(8);
		button.connectClicked(onClick);
		
		return button;
	}
}
