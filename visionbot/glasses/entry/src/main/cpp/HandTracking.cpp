#include "HandTracking.h"
#include <fstream>
#include <sstream>
#include <iostream>
#include <cmath>
#include <algorithm>
#include <numeric>
#include "hilog/log.h"

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3200  // 全局domain宏，标识业务领域
#define LOG_TAG "mytest"   // 全局tag宏，标识模块日志tag

using namespace std;
using namespace cv;

// ==================== PalmDetector ====================

PalmDetector::PalmDetector(const string& model_path, 
                         const vector<Anchor>& anchors,
                         const Size& input_size,
                         float score_thresh)
    : input_size_(input_size)
    , anchors_(anchors)
    , score_thresh_(score_thresh)
    , env_(ORT_LOGGING_LEVEL_WARNING, "PalmDetector")
    , session_(nullptr) {  // 先初始化为 nullptr
    #ifdef _WIN32
        std::wstring wmodel_path(model_path.begin(), model_path.end());
        session_ = Ort::Session(env_, wmodel_path.c_str(), Ort::SessionOptions{});
    #else
        session_ = Ort::Session(env_, model_path.c_str(), Ort::SessionOptions{});
    #endif
    
    // 获取输入输出信息
    Ort::AllocatorWithDefaultOptions allocator;

    // 输入信息
    size_t num_inputs = session_.GetInputCount();
    input_names_.resize(num_inputs);
    input_name_strs_.resize(num_inputs);
    for(size_t i = 0; i < num_inputs; ++i) {
        auto name_ptr = session_.GetInputNameAllocated(i, allocator);
        input_name_strs_[i] = name_ptr.get();
        input_names_[i] = input_name_strs_[i].c_str();
        auto type_info = session_.GetInputTypeInfo(i);
        auto tensor_info = type_info.GetTensorTypeAndShapeInfo();
        input_shape_ = tensor_info.GetShape();
    }

    // 输出信息
    size_t num_outputs = session_.GetOutputCount();
    output_names_.resize(num_outputs);
    output_name_strs_.resize(num_outputs);
    for(size_t i = 0; i < num_outputs; ++i) {
        auto name_ptr = session_.GetOutputNameAllocated(i, allocator);
        output_name_strs_[i] = name_ptr.get();
        output_names_[i] = output_name_strs_[i].c_str();
    }
}

PalmDetector::~PalmDetector() {
    // Ort会自动清理资源
}

Mat PalmDetector::preprocess(const Mat& image_bgr, float& scale, 
                           Point2f& pad_bias) const {
    int ih = image_bgr.rows;
    int iw = image_bgr.cols;
    int th = input_size_.height;
    int tw = input_size_.width;
    
    scale = min(static_cast<float>(tw) / iw, static_cast<float>(th) / ih);
    int nw = static_cast<int>(iw * scale);
    int nh = static_cast<int>(ih * scale);
    
    Mat resized;
    resize(image_bgr, resized, Size(nw, nh));
    
    int pad_w = tw - nw;
    int pad_h = th - nh;
    int pad_left = pad_w / 2;
    int pad_right = pad_w - pad_left;
    int pad_top = pad_h / 2;
    int pad_bottom = pad_h - pad_top;
    
    Mat padded;
    copyMakeBorder(resized, padded, pad_top, pad_bottom, pad_left, pad_right,
                  BORDER_CONSTANT, Scalar(0, 0, 0));
    
    pad_bias.x = pad_left / scale;
    pad_bias.y = pad_top / scale;
    
    return padded;
}

PalmDetection PalmDetector::detect(const Mat& image_bgr) {
    PalmDetection result;
    
    float scale;
    Point2f pad_bias;
    Mat processed = preprocess(image_bgr, scale, pad_bias);
    
    // BGR -> RGB, 0-1 float
    Mat img_rgb;
    cvtColor(processed, img_rgb, COLOR_BGR2RGB);
    
    Mat blob;
    img_rgb.convertTo(blob, CV_32F, 1.0 / 255.0);
    
    // 准备输入张量
    vector<float> input_data(blob.rows * blob.cols * 3);
    memcpy(input_data.data(), blob.data, input_data.size() * sizeof(float));
    
    vector<int64_t> input_shape = {1, blob.rows, blob.cols, 3};
    Ort::MemoryInfo memory_info = Ort::MemoryInfo::CreateCpu(
        OrtAllocatorType::OrtArenaAllocator, OrtMemType::OrtMemTypeDefault);
    
    Ort::Value input_tensor = Ort::Value::CreateTensor<float>(
        memory_info, input_data.data(), input_data.size(),
        input_shape.data(), input_shape.size());
    
    // 推理
    auto outputs = session_.Run(Ort::RunOptions{nullptr},
                               input_names_.data(), &input_tensor, 1,
                               output_names_.data(), output_names_.size());
    
    // 解析输出
    float* regressors_data = outputs[0].GetTensorMutableData<float>();
    float* scores_data = outputs[1].GetTensorMutableData<float>();
    
    auto regressors_shape = outputs[0].GetTensorTypeAndShapeInfo().GetShape();
    auto scores_shape = outputs[1].GetTensorTypeAndShapeInfo().GetShape();
    
    int ih = image_bgr.rows;
    int iw = image_bgr.cols;
    float input_w = static_cast<float>(input_size_.width);
    float input_h = static_cast<float>(input_size_.height);
    float scale_long = max(ih, iw);
    
    float best_score = 0.0f;
    Rect2f best_box;
    vector<Point2f> best_kps;
    
    for(int i = 0; i < anchors_.size(); ++i) {
        float score = HandTrackingUtils::sigmoid(scores_data[i]);
        if(score < score_thresh_) continue;
        
        const Anchor& anchor = anchors_[i];
        float* reg = regressors_data + i * 18;
        
        // 边界框解码
        float cx_delta = reg[0] / input_w;
        float cy_delta = reg[1] / input_h;
        float w_delta = reg[2] / input_w;
        float h_delta = reg[3] / input_h;
        
        float x1 = (cx_delta - w_delta / 2.0f + anchor.cx) * scale_long - pad_bias.x;
        float y1 = (cy_delta - h_delta / 2.0f + anchor.cy) * scale_long - pad_bias.y;
        float x2 = (cx_delta + w_delta / 2.0f + anchor.cx) * scale_long - pad_bias.x;
        float y2 = (cy_delta + h_delta / 2.0f + anchor.cy) * scale_long - pad_bias.y;
        
        // 裁剪到图像边界
        x1 = max(0.0f, min(static_cast<float>(iw - 1), x1));
        y1 = max(0.0f, min(static_cast<float>(ih - 1), y1));
        x2 = max(0.0f, min(static_cast<float>(iw - 1), x2));
        y2 = max(0.0f, min(static_cast<float>(ih - 1), y2));
        
        // 关键点解码
        vector<Point2f> kps(7);
        for(int j = 0; j < 7; ++j) {
            float dx = reg[4 + j * 2] / input_w + anchor.cx;
            float dy = reg[5 + j * 2] / input_h + anchor.cy;
            float px = dx * scale_long - pad_bias.x;
            float py = dy * scale_long - pad_bias.y;
            px = max(0.0f, min(static_cast<float>(iw - 1), px));
            py = max(0.0f, min(static_cast<float>(ih - 1), py));
            kps[j] = Point2f(px, py);
        }
        
        if(score > best_score) {
            best_score = score;
            best_box = Rect2f(x1, y1, x2 - x1, y2 - y1);
            best_kps = kps;
        }
    }
    
    if(best_score > 0) {
        result.bbox = best_box;
        result.keypoints = best_kps;
        result.score = best_score;
        result.valid = true;
    }
    
    return result;
}

// ==================== HandLandmarkDetector ====================

HandLandmarkDetector::HandLandmarkDetector(const string& model_path,
                                         const Size& input_size)
    : input_size_(input_size)
    , env_(ORT_LOGGING_LEVEL_WARNING, "HandLandmarkDetector")
    , session_(nullptr) {  // 先初始化为 nullptr
    #ifdef _WIN32
        std::wstring wmodel_path(model_path.begin(), model_path.end());
        session_ = Ort::Session(env_, wmodel_path.c_str(), Ort::SessionOptions{});
    #else
        session_ = Ort::Session(env_, model_path.c_str(), Ort::SessionOptions{});
    #endif
    
    Ort::AllocatorWithDefaultOptions allocator;

    // 输入信息
    size_t num_inputs = session_.GetInputCount();
    input_names_.resize(num_inputs);
    input_name_strs_.resize(num_inputs);
    for(size_t i = 0; i < num_inputs; ++i) {
        auto name_ptr = session_.GetInputNameAllocated(i, allocator);
        input_name_strs_[i] = name_ptr.get();
        input_names_[i] = input_name_strs_[i].c_str();
    }

    // 输出信息
    size_t num_outputs = session_.GetOutputCount();
    output_names_.resize(num_outputs);
    output_name_strs_.resize(num_outputs);
    for(size_t i = 0; i < num_outputs; ++i) {
        auto name_ptr = session_.GetOutputNameAllocated(i, allocator);
        output_name_strs_[i] = name_ptr.get();
        output_names_[i] = output_name_strs_[i].c_str();
    }
}

HandLandmarkDetector::~HandLandmarkDetector() {
    // 自动清理
}

HandLandmarkDetector::CropResult HandLandmarkDetector::cropAndPadFromPalm(const Mat& image,
    const vector<Point2f>& palm_bbox,
    bool for_rotation) const {
    CropResult result;

    // 平移边界框
    Point2f wh_palm_bbox = palm_bbox[1] - palm_bbox[0];
    Point2f shift_vector(0, for_rotation ? 0 : -0.4f);
    shift_vector.x *= wh_palm_bbox.x;
    shift_vector.y *= wh_palm_bbox.y;

    vector<Point2f> shifted_bbox = palm_bbox;
    for (auto& pt : shifted_bbox) {
        pt += shift_vector;
    }

    // 放大边界框
    Point2f center = (shifted_bbox[0] + shifted_bbox[1]) * 0.5f;
    wh_palm_bbox = shifted_bbox[1] - shifted_bbox[0];  // 更新wh_palm_bbox
    float enlarge_scale = for_rotation ? 4.0f : 3.0f;
    Point2f new_half_size = wh_palm_bbox * enlarge_scale * 0.5f;

    vector<Point2f> enlarged_bbox = {
        center - new_half_size,
        center + new_half_size
    };

    // 裁剪到图像边界
    int x1 = max(0, static_cast<int>(enlarged_bbox[0].x));
    int y1 = max(0, static_cast<int>(enlarged_bbox[0].y));
    int x2 = min(image.cols, static_cast<int>(enlarged_bbox[1].x));  // 注意：Python使用image.shape[1]，是开区间
    int y2 = min(image.rows, static_cast<int>(enlarged_bbox[1].y));

    Rect roi(x1, y1, x2 - x1, y2 - y1);
    Mat cropped = image(roi).clone();
    result.palm_bbox = { Point2f(x1, y1), Point2f(x2, y2) };

    // 填充
    int side_len;
    if (for_rotation) {
        side_len = static_cast<int>(norm(Vec2f(static_cast<float>(cropped.cols),
            static_cast<float>(cropped.rows))));
    }
    else {
        side_len = max(cropped.rows, cropped.cols);
    }

    int pad_h = side_len - cropped.rows;
    int pad_w = side_len - cropped.cols;
    int left = pad_w / 2;
    int top = pad_h / 2;
    int right = pad_w - left;
    int bottom = pad_h - top;

    copyMakeBorder(cropped, result.image, top, bottom, left, right,
        BORDER_CONSTANT, Scalar(0, 0, 0));

    // 计算偏移量
    result.bias = result.palm_bbox[0] - Point2f(left, top);

    return result;
}

HandLandmarkDetector::PreprocessResult HandLandmarkDetector::preprocess(
    const Mat& image,
    const Rect2f& palm_box,
    const vector<Point2f>& palm_kps) const {

    PreprocessResult result;

    // 转换边界框格式
    vector<Point2f> palm_bbox_pts = {
        Point2f(palm_box.x, palm_box.y),
        Point2f(palm_box.x + palm_box.width, palm_box.y + palm_box.height)
    };

    // 第一次裁剪和填充
    CropResult crop1 = cropAndPadFromPalm(image, palm_bbox_pts, true);
    Point2f pad_bias = crop1.bias;

    // 转换为RGB
    Mat rgb_cropped;
    cvtColor(crop1.image, rgb_cropped, COLOR_BGR2RGB);

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

#ifndef M_PI_2
#define M_PI_2 1.57079632679489661923
#endif

    // 调整关键点坐标（减去偏移量）
    vector<Point2f> adjusted_kps(palm_kps.size());
    for (size_t i = 0; i < palm_kps.size(); i++) {
        adjusted_kps[i] = palm_kps[i] - pad_bias;
    }

    // 计算旋转角度
    Point2f p1 = adjusted_kps[0];
    Point2f p2 = adjusted_kps[2];
    float radians = M_PI_2 - atan2(-(p2.y - p1.y), p2.x - p1.x);
    radians = radians - 2 * M_PI * floor((radians + M_PI) / (2 * M_PI));
    float angle = radians * 180.0f / M_PI;

    // 调整边界框坐标
    vector<Point2f> adjusted_bbox = {
        crop1.palm_bbox[0] - pad_bias,
        crop1.palm_bbox[1] - pad_bias
    };

    // 获取旋转中心和矩阵
    Point2f center = (adjusted_bbox[0] + adjusted_bbox[1]) * 0.5f;
    Mat rot_mat = getRotationMatrix2D(center, angle, 1.0);

    // 旋转图像
    Mat rotated;
    warpAffine(rgb_cropped, rotated, rot_mat, rgb_cropped.size());

    // 旋转关键点获取新的边界框
    vector<Point2f> rotated_kps(adjusted_kps.size());
    for (size_t i = 0; i < adjusted_kps.size(); i++) {
        float x = adjusted_kps[i].x;
        float y = adjusted_kps[i].y;
        rotated_kps[i].x = rot_mat.at<double>(0, 0) * x + rot_mat.at<double>(0, 1) * y + rot_mat.at<double>(0, 2);
        rotated_kps[i].y = rot_mat.at<double>(1, 0) * x + rot_mat.at<double>(1, 1) * y + rot_mat.at<double>(1, 2);
    }

    // 计算旋转后的边界框
    float min_x = INFINITY, min_y = INFINITY, max_x = -INFINITY, max_y = -INFINITY;
    for (const auto& pt : rotated_kps) {
        min_x = min(min_x, pt.x);
        min_y = min(min_y, pt.y);
        max_x = max(max_x, pt.x);
        max_y = max(max_y, pt.y);
    }

    vector<Point2f> rotated_bbox_pts = {
        Point2f(min_x, min_y),
        Point2f(max_x, max_y)
    };

    // 第二次裁剪和填充
    CropResult crop2 = cropAndPadFromPalm(rotated, rotated_bbox_pts, false);

    // 调整大小到输入尺寸
    Mat resized;
    resize(crop2.image, resized, input_size_);

    // 转换为float并归一化
    resized.convertTo(result.blob, CV_32FC3, 1.0 / 255.0);

    // 添加batch维度（可选，如果需要和Python完全一致）
    result.blob = result.blob;
    result.rotated_palm_bbox = crop2.palm_bbox;
    result.angle = angle;
    result.rotation_matrix = rot_mat.clone();
    result.pad_bias = pad_bias;

    return result;
}

HandLandmarkDetector::PostprocessResult HandLandmarkDetector::postprocess(
    const std::vector<Ort::Value>& outputs,
    const std::vector<cv::Point2f>& rotated_palm_bbox,
    float angle,
    const cv::Mat& rotation_matrix,
    const cv::Point2f& pad_bias) const{

    PostprocessResult result;

    // 获取输出张量
    const auto& landmarks_tensor = outputs[0];
    const auto& conf_tensor = outputs[1];
    const auto& handedness_tensor = outputs[2];
    const auto& world_landmarks_tensor = outputs[3];

    // 检查置信度
    auto conf_info = conf_tensor.GetTensorTypeAndShapeInfo();
    const float* conf_data = conf_tensor.GetTensorData<float>();
    result.confidence = conf_data[0];

    if (result.confidence < 0.9f) {
        return result;  // 返回空的result
    }

    // 获取handedness
    auto handedness_info = handedness_tensor.GetTensorTypeAndShapeInfo();
    const float* handedness_data = handedness_tensor.GetTensorData<float>();
    result.handedness = handedness_data[0];

    // 获取landmarks (shape: [1, 63] -> [21, 3])
    auto landmarks_info = landmarks_tensor.GetTensorTypeAndShapeInfo();
    const float* landmarks_data = landmarks_tensor.GetTensorData<float>();
    size_t landmarks_size = landmarks_info.GetElementCount();  // 应该是63

    // 获取world landmarks
    auto world_info = world_landmarks_tensor.GetTensorTypeAndShapeInfo();
    const float* world_data = world_landmarks_tensor.GetTensorData<float>();

    // 重组成21个点
    result.landmarks.resize(21);
    result.world_landmarks.resize(21);

    for (int i = 0; i < 21; i++) {
        result.landmarks[i] = cv::Point3f(
            landmarks_data[i * 3],
            landmarks_data[i * 3 + 1],
            landmarks_data[i * 3 + 2]
        );
        result.world_landmarks[i] = cv::Point3f(
            world_data[i * 3],
            world_data[i * 3 + 1],
            world_data[i * 3 + 2]
        );
    }

    // 转换坐标回到输入坐标空间
    cv::Point2f wh_rotated_palm_bbox = rotated_palm_bbox[1] - rotated_palm_bbox[0];
    cv::Point2f scale_factor = cv::Point2f(
        wh_rotated_palm_bbox.x / 224.0f,
        wh_rotated_palm_bbox.y / 224.0f
    );
    float max_scale = std::max(scale_factor.x, scale_factor.y);

    // 应用缩放
    for (int i = 0; i < 21; i++) {
        // landmarks缩放
        result.landmarks[i].x = (result.landmarks[i].x - 112.0f) * max_scale;
        result.landmarks[i].y = (result.landmarks[i].y - 112.0f) * max_scale;
        result.landmarks[i].z = result.landmarks[i].z * max_scale;

        // world landmarks缩放（只有x,y需要，z保持原样）
        result.world_landmarks[i].x = (result.world_landmarks[i].x - 112.0f) * max_scale;
        result.world_landmarks[i].y = (result.world_landmarks[i].y - 112.0f) * max_scale;
        // world_landmarks的z已经是世界坐标，不需要缩放
    }

    // 应用旋转（反旋转）
    float angle_rad = -angle * CV_PI / 180.0f;  // 注意：Python中是angle，这里需要反旋转
    cv::Mat coords_rotation_matrix = (cv::Mat_<double>(2, 3) <<
        std::cos(angle_rad), -std::sin(angle_rad), 0,
        std::sin(angle_rad), std::cos(angle_rad), 0);

    // 旋转landmarks
    for (int i = 0; i < 21; i++) {
        float x = result.landmarks[i].x;
        float y = result.landmarks[i].y;
        result.landmarks[i].x = coords_rotation_matrix.at<double>(0, 0) * x +
            coords_rotation_matrix.at<double>(1, 0) * y;
        result.landmarks[i].y = coords_rotation_matrix.at<double>(0, 1) * x +
            coords_rotation_matrix.at<double>(1, 1) * y;

        // 旋转world landmarks的x,y
        x = result.world_landmarks[i].x;
        y = result.world_landmarks[i].y;
        result.world_landmarks[i].x = coords_rotation_matrix.at<double>(0, 0) * x +
            coords_rotation_matrix.at<double>(0, 1) * y;
        result.world_landmarks[i].y = coords_rotation_matrix.at<double>(1, 0) * x +
            coords_rotation_matrix.at<double>(1, 1) * y;
    }

    // 计算逆旋转矩阵
    cv::Mat rotation_component = (cv::Mat_<double>(2, 2) <<
        rotation_matrix.at<double>(0, 0), rotation_matrix.at<double>(1, 0),
        rotation_matrix.at<double>(0, 1), rotation_matrix.at<double>(1, 1));

    cv::Mat translation_component = (cv::Mat_<double>(2, 1) <<
        rotation_matrix.at<double>(0, 2),
        rotation_matrix.at<double>(1, 2));

    cv::Mat inverted_translation = -rotation_component * translation_component;

    cv::Mat inverse_rotation_matrix = cv::Mat::zeros(2, 3, CV_64F);
    rotation_component.copyTo(inverse_rotation_matrix(cv::Rect(0, 0, 2, 2)));
    inverted_translation.copyTo(inverse_rotation_matrix.col(2));

    // 计算原始中心点
    cv::Point2f center = (rotated_palm_bbox[0] + rotated_palm_bbox[1]) * 0.5f;
    cv::Mat center_homogeneous = (cv::Mat_<double>(3, 1) << center.x, center.y, 1.0);
    cv::Mat original_center_mat = inverse_rotation_matrix * center_homogeneous;
    cv::Point2f original_center(original_center_mat.at<double>(0, 0),
        original_center_mat.at<double>(1, 0));

    // 应用逆变换和平移
    for (int i = 0; i < 21; i++) {
        result.landmarks[i].x += original_center.x + pad_bias.x;
        result.landmarks[i].y += original_center.y + pad_bias.y;
    }

    // 计算边界框
    float min_x = INFINITY, min_y = INFINITY, max_x = -INFINITY, max_y = -INFINITY;
    for (int i = 0; i < 21; i++) {
        min_x = std::min(min_x, result.landmarks[i].x);
        min_y = std::min(min_y, result.landmarks[i].y);
        max_x = std::max(max_x, result.landmarks[i].x);
        max_y = std::max(max_y, result.landmarks[i].y);
    }

    result.bbox = {
        cv::Point2f(min_x, min_y),
        cv::Point2f(max_x, max_y)
    };

    // 平移边界框
    cv::Point2f wh_bbox = result.bbox[1] - result.bbox[0];
    cv::Point2f shift_vector(0.0f, -0.1f);
    shift_vector.x *= wh_bbox.x;
    shift_vector.y *= wh_bbox.y;

    result.bbox[0] += shift_vector;
    result.bbox[1] += shift_vector;

    // 放大边界框
    cv::Point2f center_bbox = (result.bbox[0] + result.bbox[1]) * 0.5f;
    wh_bbox = result.bbox[1] - result.bbox[0];
    cv::Point2f new_half_size = wh_bbox * 1.65f * 0.5f;

    result.bbox[0] = center_bbox - new_half_size;
    result.bbox[1] = center_bbox + new_half_size;

    return result;
}

HandLandmark HandLandmarkDetector::infer(const Mat& image_bgr,
                                       const Rect2f& palm_bbox,
                                       const vector<Point2f>& palm_kps) {
    HandLandmark result;
    
    // 预处理
    PreprocessResult pre = preprocess(image_bgr, palm_bbox, palm_kps);
    
    // 准备输入张量
    vector<float> input_data(pre.blob.rows * pre.blob.cols * 3);
    memcpy(input_data.data(), pre.blob.data, input_data.size() * sizeof(float));
    
    vector<int64_t> input_shape = {1, pre.blob.rows, pre.blob.cols, 3};
    Ort::MemoryInfo memory_info = Ort::MemoryInfo::CreateCpu(
        OrtAllocatorType::OrtArenaAllocator, OrtMemType::OrtMemTypeDefault);
    
    Ort::Value input_tensor = Ort::Value::CreateTensor<float>(
        memory_info, input_data.data(), input_data.size(),
        input_shape.data(), input_shape.size());
    
    // 推理
    auto outputs = session_.Run(Ort::RunOptions{nullptr},
                               input_names_.data(), &input_tensor, 1,
                               output_names_.data(), output_names_.size());
    
    // 解析输出
    PostprocessResult post_res = postprocess(outputs, pre.rotated_palm_bbox,
                                    pre.angle, pre.rotation_matrix, pre.pad_bias);

    if (post_res.confidence > 0.9f) {
        result.landmarks = post_res.landmarks;
        result.valid = true;
    }
    
    return result;
}

// ==================== 工具函数实现 ====================

namespace HandTrackingUtils {
    
vector<Anchor> loadAnchors(const string& csv_path) {    
    vector<Anchor> anchors;
    ifstream file(csv_path);
    
    string line;
    while(getline(file, line)) {
        stringstream ss(line);
        vector<float> values;
        string value;
        
        while(getline(ss, value, ',')) {
            values.push_back(stof(value));
        }
        
        if(values.size() >= 4) {
            anchors.push_back({values[0], values[1], values[2], values[3]});
        }
    }
    
    return anchors;
}

Mat letterboxImage(const Mat& image,
                  const Size& target_size,
                  float& scale,
                  Point2f& pad_bias) {
    int ih = image.rows;
    int iw = image.cols;
    int th = target_size.height;
    int tw = target_size.width;
    
    scale = min(static_cast<float>(tw) / iw, static_cast<float>(th) / ih);
    int nw = static_cast<int>(iw * scale);
    int nh = static_cast<int>(ih * scale);
    
    Mat resized;
    resize(image, resized, Size(nw, nh));
    
    int pad_w = tw - nw;
    int pad_h = th - nh;
    int pad_left = pad_w / 2;
    int pad_right = pad_w - pad_left;
    int pad_top = pad_h / 2;
    int pad_bottom = pad_h - pad_top;
    
    Mat padded;
    copyMakeBorder(resized, padded, pad_top, pad_bottom, pad_left, pad_right,
                  BORDER_CONSTANT, Scalar(0, 0, 0));
    
    pad_bias.x = pad_left / scale;
    pad_bias.y = pad_top / scale;
    
    return padded;
}

float sigmoid(float x) {
    return 1.0f / (1.0f + exp(-x));
}

void drawLandmarks(Mat& image,
                  const vector<Point2f>& landmarks,
                  const Scalar& color,
                  int radius) {
    for(const auto& pt : landmarks) {
        circle(image, Point(static_cast<int>(pt.x), static_cast<int>(pt.y)),
               radius, color, -1);
    }
}

void drawPalmDetection(Mat& image, const PalmDetection& detection) {
    if(!detection.valid) return;
    
    // 绘制边界框
    rectangle(image, 
              Point(static_cast<int>(detection.bbox.x), 
                    static_cast<int>(detection.bbox.y)),
              Point(static_cast<int>(detection.bbox.x + detection.bbox.width),
                    static_cast<int>(detection.bbox.y + detection.bbox.height)),
              Scalar(0, 0, 255), 2);
    
    // 绘制关键点
    drawLandmarks(image, detection.keypoints, Scalar(0, 255, 0));
    
    // 显示分数
    string score_text = format("Score: %.3f", detection.score);
    putText(image, score_text, 
            Point(static_cast<int>(detection.bbox.x), 
                  static_cast<int>(detection.bbox.y) - 10),
            FONT_HERSHEY_SIMPLEX, 0.5, Scalar(0, 0, 255), 2);
}

void drawHandLandmarks(Mat& image, const HandLandmark& landmarks) {
    if(!landmarks.valid) return;
    
    // 绘制21个关键点
    vector<Point2f> points_2d;
    for(const auto& pt : landmarks.landmarks) {
        points_2d.push_back(Point2f(pt.x, pt.y));
    }

    std::vector<cv::Point2f>points_todraw;
    points_todraw.assign(points_2d.begin() + 5, points_2d.begin() + 8);
    drawLandmarks(image, points_todraw, cv::Scalar(0, 255, 0), 18);
    points_todraw.assign(points_2d.begin() + 8, points_2d.begin() + 9);
    drawLandmarks(image, points_todraw, cv::Scalar(0, 255, 0), 30);
    
    // 绘制连线（简化版本）
//    if(points_2d.size() >= 21) {
//        // 手掌关键点连线
//        vector<pair<int, int>> connections = {
//            {0, 1}, {1, 2}, {2, 3}, {3, 4},    // 拇指
//            {0, 5}, {5, 6}, {6, 7}, {7, 8},    // 食指
//            {0, 9}, {9, 10}, {10, 11}, {11, 12}, // 中指
//            {0, 13}, {13, 14}, {14, 15}, {15, 16}, // 无名指
//            {0, 17}, {17, 18}, {18, 19}, {19, 20}  // 小指
//        };
//        
//        for(const auto& conn : connections) {
//            line(image, 
//                 Point(static_cast<int>(points_2d[conn.first].x),
//                       static_cast<int>(points_2d[conn.first].y)),
//                 Point(static_cast<int>(points_2d[conn.second].x),
//                       static_cast<int>(points_2d[conn.second].y)),
//                 Scalar(255, 0, 0), 2);
//        }
//    }
}

cv::Mat cropFingertipRegion(
    const cv::Mat& src,
    const HandLandmark& landmarks,
    float crop_ratio,
    float tip_position_ratio
) {
    // 检查输入参数
    if(!landmarks.valid) return src;
    
    vector<Point2f> points_2d;
    for(const auto& pt : landmarks.landmarks) {
        points_2d.push_back(Point2f(pt.x, pt.y));
    }
    
    // 获取食指指尖坐标 (index 8)
    const cv::Point2f& tip_point = points_2d[8];
    int x_tip = static_cast<int>(tip_point.x);
    int y_tip = static_cast<int>(tip_point.y);
    
    // 获取原图尺寸
    int h = src.rows;
    int w = src.cols;
    
    // 计算截图大小（取原图宽高中较小值的指定比例）
    int crop_size = static_cast<int>(std::min(h, w) * crop_ratio);
    
    // 计算指尖在截图中的目标位置（右下角约1/5处）
    int target_x = static_cast<int>(crop_size * tip_position_ratio);
    int target_y = static_cast<int>(crop_size * tip_position_ratio);
    
    // 计算截图区域的左上角坐标
    int x1 = x_tip - target_x;
    int y1 = y_tip - target_y;
    int x2 = x1 + crop_size;
    int y2 = y1 + crop_size;
    
    // 边界修正：如果超出原图范围，调整截图区域
    if (x1 < 0) {
        x1 = 0;
        x2 = crop_size;
    }
    if (y1 < 0) {
        y1 = 0;
        y2 = crop_size;
    }
    if (x2 > w) {
        x2 = w;
        x1 = std::max(0, w - crop_size);
    }
    if (y2 > h) {
        y2 = h;
        y1 = std::max(0, h - crop_size);
    }
    
    // 确保截图区域有效
    if (x1 >= x2 || y1 >= y2 || x1 < 0 || y1 < 0 || x2 > w || y2 > h) {
        return cv::Mat();
    }
    
    // 截取指尖区域
    cv::Rect roi(x1, y1, x2 - x1, y2 - y1);
    cv::Mat fingertip_crop = src(roi).clone();
    
    return fingertip_crop;
}

} // namespace HandTrackingUtils//
// Created on 2026/1/22.
//
// Node APIs are not fully supported. To solve the compilation error of the interface cannot be found,
// please include "napi/native_api.h".

