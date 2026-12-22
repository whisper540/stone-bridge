use super::Core;
use std::{sync::Arc, thread, time::Duration};
use tauri::{
    image::Image,
    menu::{Menu, MenuItem},
    tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent},
    App, AppHandle, Manager,
};

fn show_main(app: &AppHandle) {
    if let Some(window) = app.get_webview_window("main") {
        let _ = window.unminimize();
        let _ = window.show();
        let _ = window.set_focus();
    }
}

fn status_icon(icon: &Image<'_>, color: [u8; 3]) -> Image<'static> {
    let mut pixels = icon.rgba().to_vec();
    for (i, pixel) in pixels.chunks_exact_mut(4).enumerate() {
        let x = (i % icon.width() as usize) as f32 + 0.5;
        let y = (i / icon.width() as usize) as f32 + 0.5;
        let distance = (x - 26.0).hypot(y - 6.0);
        let coverage = (6.0 - distance).clamp(0.0, 1.0);
        if coverage == 0.0 {
            continue;
        }
        let fill = (4.6 - distance).clamp(0.0, 1.0);
        let background = f32::from(pixel[3]) / 255.0 * (1.0 - coverage);
        let alpha = coverage + background;
        for channel in 0..3 {
            let badge = 250.0 * (1.0 - fill) + f32::from(color[channel]) * fill;
            pixel[channel] =
                ((badge * coverage + f32::from(pixel[channel]) * background) / alpha).round() as u8;
        }
        pixel[3] = (alpha * 255.0).round() as u8;
    }
    Image::new_owned(pixels, icon.width(), icon.height())
}

pub fn setup(app: &App, core: Arc<Core>) -> tauri::Result<()> {
    let show = MenuItem::with_id(app, "show-main", "显示主界面", true, None::<&str>)?;
    let quit = MenuItem::with_id(app, "exit-app", "退出软件", true, None::<&str>)?;
    let menu = Menu::with_items(app, &[&show, &quit])?;
    let red = [222, 48, 66];
    let icon = Image::from_bytes(include_bytes!("../icons/32x32.png"))?;
    let tray = TrayIconBuilder::new()
        .icon(status_icon(&icon, red))
        .tooltip("stone-bridge · 未连接")
        .menu(&menu)
        .show_menu_on_left_click(false)
        .on_menu_event(|app, event| match event.id().as_ref() {
            "show-main" => show_main(app),
            "exit-app" => app.exit(0),
            _ => {}
        })
        .on_tray_icon_event(|tray, event| {
            if matches!(
                event,
                TrayIconEvent::Click {
                    button: MouseButton::Left,
                    button_state: MouseButtonState::Up,
                    ..
                }
            ) {
                show_main(tray.app_handle());
            }
        })
        .build(app)?;

    thread::spawn(move || {
        let mut index = 0usize;
        let mut previous = None;
        loop {
            if let Ok(sites) = core.sites() {
                let sites: Vec<_> = sites.iter().filter(|site| !site.revoked).collect();
                let states: Vec<_> = sites
                    .iter()
                    .map(|site| {
                        let (verified, _, _) = core.link_status(site);
                        if verified {
                            ([31, 176, 100], "已连接")
                        } else if site.enabled {
                            ([236, 165, 20], "正在连接或重连")
                        } else {
                            (red, "未连接")
                        }
                    })
                    .collect();
                let (color, tooltip) = if sites.is_empty() {
                    index = 0;
                    (red, "stone-bridge · 未连接".to_owned())
                } else {
                    index %= sites.len();
                    let mut tooltip = format!("{} {}", sites[index].label, states[index].1);
                    for (i, (site, (_, status))) in sites.iter().zip(&states).enumerate() {
                        if i != index {
                            tooltip.push_str(&format!("\n{} {}", site.label, status));
                        }
                    }
                    let color = states[index].0;
                    index += 1;
                    (color, tooltip)
                };
                if previous.as_ref() != Some(&(color, tooltip.clone())) {
                    let _ = tray.set_icon(Some(status_icon(&icon, color)));
                    if cfg!(windows) {
                        let tooltip = String::from_utf16_lossy(
                            &tooltip.encode_utf16().take(127).collect::<Vec<_>>(),
                        );
                        let _ = tray.set_tooltip(Some(tooltip));
                    } else {
                        let _ = tray.set_tooltip(Some(&tooltip));
                    }
                    previous = Some((color, tooltip));
                }
            }
            thread::sleep(Duration::from_secs(2));
        }
    });
    Ok(())
}
