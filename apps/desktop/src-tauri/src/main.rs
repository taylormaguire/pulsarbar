#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
mod backend;
mod model;
use pulsarbar_providers::{process, providers};
#[cfg(test)]
mod tests;

use backend::Backend;
use std::sync::{atomic::Ordering, Arc, LazyLock};
use tauri::{
    tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent},
    Manager, PhysicalPosition, PhysicalSize,
};

struct CachedTrayIcon {
    rgba: Vec<u8>,
    width: u32,
    height: u32,
}

static PLAIN_TRAY_ICON: LazyLock<CachedTrayIcon> = LazyLock::new(|| {
    let icon = tauri::image::Image::from_bytes(include_bytes!("../../app/assets/tray-icon.png"))
        .expect("Bundled PULSARBAR orbital mark must decode");
    CachedTrayIcon {
        rgba: icon.rgba().to_vec(),
        width: icon.width(),
        height: icon.height(),
    }
});

static BADGED_TRAY_ICON: LazyLock<CachedTrayIcon> = LazyLock::new(|| {
    let width = PLAIN_TRAY_ICON.width as usize;
    let height = PLAIN_TRAY_ICON.height as usize;
    let mut rgba = PLAIN_TRAY_ICON.rgba.clone();
    let cx = width as f64 * (27.0 / 32.0);
    let cy = height as f64 * (5.0 / 32.0);
    let radius_sq = (width.min(height) as f64 * (4.0 / 32.0)).powi(2);
    for y in 0..height {
        for x in 0..width {
            if (x as f64 - cx).powi(2) + (y as f64 - cy).powi(2) < radius_sq {
                let i = (y * width + x) * 4;
                rgba[i..i + 4].copy_from_slice(&[255, 179, 64, 255]);
            }
        }
    }
    CachedTrayIcon {
        rgba,
        width: PLAIN_TRAY_ICON.width,
        height: PLAIN_TRAY_ICON.height,
    }
});

pub fn tray_icon(badge: bool) -> tauri::image::Image<'static> {
    let cached = if badge {
        &*BADGED_TRAY_ICON
    } else {
        &*PLAIN_TRAY_ICON
    };
    tauri::image::Image::new_owned(cached.rgba.clone(), cached.width, cached.height)
}

pub fn show(app: &tauri::AppHandle, anchor: Option<(f64, f64)>) {
    if let Some(window) = app.get_webview_window("main") {
        let monitor = anchor
            .and_then(|(x, y)| {
                window.available_monitors().ok()?.into_iter().find(|m| {
                    let p = m.position();
                    let s = m.size();
                    x >= p.x as f64
                        && y >= p.y as f64
                        && x < (p.x as f64 + s.width as f64)
                        && y < (p.y as f64 + s.height as f64)
                })
            })
            .or_else(|| window.current_monitor().ok().flatten());
        if let Some(monitor) = monitor {
            let scale = monitor.scale_factor();
            let area = monitor.work_area();
            let width = (760. * scale).min(area.size.width as f64) as u32;
            let height =
                (820. * scale).min((area.size.height as f64 - 16. * scale).max(300.)) as u32;
            let x = anchor
                .map(|p| p.0 - width as f64 / 2.)
                .unwrap_or(area.position.x as f64 + area.size.width as f64 - width as f64);
            let y = if anchor
                .map(|p| p.1 < (area.position.y as f64 + area.size.height as f64 / 2.))
                .unwrap_or(false)
            {
                area.position.y as f64
            } else {
                area.position.y as f64 + area.size.height as f64 - height as f64
            };
            let x = x
                .max(area.position.x as f64)
                .min(area.position.x as f64 + area.size.width as f64 - width as f64);
            let _ = window.set_size(PhysicalSize::new(width, height));
            let _ = window.set_position(PhysicalPosition::new(x as i32, y as i32));
        }
        let _ = window.show();
        let _ = window.set_focus();
    }
}
fn main() {
    tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, _, _| {
            show(app, None)
        }))
        .plugin(tauri_plugin_dialog::init())
        .plugin(
            tauri_plugin_opener::Builder::new()
                .open_js_links_on_click(false)
                .build(),
        )
        .setup(|app| {
            let backend = Arc::new(Backend::new(app.path().app_data_dir()?));
            app.manage(backend.clone());
            tauri::WebviewWindowBuilder::from_config(app, &app.config().app.windows[0])?
                .on_navigation(backend::dashboard_url)
                .on_new_window(|_, _| tauri::webview::NewWindowResponse::Deny)
                .on_download(|_, _| false)
                .build()?;
            let menu = tauri::menu::MenuBuilder::new(app)
                .text("open", "Open PULSARBAR")
                .text("refresh", "Refresh usage")
                .separator()
                .text("quit", "Quit")
                .build()?;
            TrayIconBuilder::with_id("ai-bar")
                .icon(tray_icon(false))
                .tooltip("PULSARBAR")
                .menu(&menu)
                .show_menu_on_left_click(false)
                .on_menu_event(|app, event| match event.id.as_ref() {
                    "open" => show(app, None),
                    "refresh" => {
                        let app = app.clone();
                        let backend = app.state::<Arc<Backend>>().inner().clone();
                        tauri::async_runtime::spawn(async move {
                            backend.refresh(app).await;
                        });
                    }
                    "quit" => app.exit(0),
                    _ => {}
                })
                .on_tray_icon_event(|tray, event| {
                    if let TrayIconEvent::Click {
                        position,
                        button: MouseButton::Left,
                        button_state: MouseButtonState::Up,
                        ..
                    } = event
                    {
                        let app = tray.app_handle();
                        if let Some(window) = app.get_webview_window("main") {
                            if window.is_visible().unwrap_or(false) {
                                let _ = window.hide();
                            } else {
                                show(app, Some((position.x, position.y)));
                            }
                        }
                    }
                })
                .build(app)?;
            let app_handle = app.handle().clone();
            tauri::async_runtime::spawn(async move {
                backend.refresh(app_handle.clone()).await;
                let mut since = std::time::Instant::now();
                loop {
                    tokio::time::sleep(std::time::Duration::from_secs(30)).await;
                    backend::notify_if_changed(&app_handle, &backend).await;
                    let minutes = backend.data.lock().await.saved.settings["interval"]
                        .as_u64()
                        .unwrap_or(5);
                    if since.elapsed().as_secs() >= minutes * 60 {
                        since = std::time::Instant::now();
                        backend.refresh(app_handle.clone()).await;
                    }
                }
            });
            show(app.handle(), None);
            Ok(())
        })
        .on_window_event(|window, event| {
            if window.label() != "main" {
                return;
            }
            match event {
                tauri::WindowEvent::CloseRequested { api, .. } => {
                    api.prevent_close();
                    let _ = window.hide();
                }
                tauri::WindowEvent::Focused(false)
                    if !window
                        .state::<Arc<Backend>>()
                        .dialog_open
                        .load(Ordering::SeqCst)
                        && !window
                            .state::<Arc<Backend>>()
                            .pinned
                            .load(Ordering::SeqCst) =>
                {
                    let _ = window.hide();
                }
                _ => {}
            }
        })
        .invoke_handler(tauri::generate_handler![
            backend::state,
            backend::omarchy_palette,
            backend::refresh,
            backend::settings,
            backend::connect,
            backend::add_account,
            backend::open_usage,
            backend::choose_cli,
            backend::history_import,
            backend::history_overview,
            backend::history_detail,
            backend::export_history,
            backend::import_history_file,
            backend::reveal_history,
            backend::set_launch_at_login,
            backend::save_openrouter_key,
            backend::remove_openrouter_key,
            backend::set_always_on_top,
            backend::weekly_digest,
            backend::export_calendar_ics,
            backend::choose_sync_folder,
            backend::sync_history_folder,
            backend::clear_sync_folder,
            backend::snooze_account,
            backend::check_updates,
            backend::open_release,
            backend::quit
        ])
        .build(tauri::generate_context!())
        .expect("PULSARBAR could not initialize")
        .run(|app, event| {
            if matches!(event, tauri::RunEvent::Exit) {
                let backend = app.state::<Arc<Backend>>().inner().clone();
                tauri::async_runtime::block_on(backend.shutdown());
            }
        });
}
